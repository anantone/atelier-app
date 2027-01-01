require "test_helper"

class AnalyseurTest < ActiveSupport::TestCase
  POEME = [ "Mon enfant, ma sœur,", "Songe à la douceur", "", "D'aller là-bas vivre ensemble !" ].freeze

  def requete(lignes, apport: false, **autres)
    RequeteAnalyse.new({ "lines" => lignes, **autres.transform_keys(&:to_s) }, apport: apport)
  end

  # Calibration « auto » : celle du régime détecté (ou demandé), identique au
  # choix explicite de cette calibration ; les versions d'un vers aussi.
  test "la calibration auto suit le régime" do
    analyseur = Analyseur.new
    { "classique" => "classique", "contemporain" => "reference" }.each do |mode, cal|
      auto = analyseur.analyser(requete(POEME, mode: mode))
      assert_equal cal, auto[:calibration]
      assert_equal analyseur.analyser(requete(POEME, mode: mode, calibration: cal))[:score], auto[:score]
    end
    assert_equal "moderne", analyseur.analyser(requete(POEME, mode: "classique", calibration: "moderne"))[:calibration]
    essai = analyseur.variantes(RequeteAnalyse.new({ "lines" => POEME, "mode" => "classique", "line" => 1,
                                                     "candidates" => [ "Songe à la douceur" ] }, variantes: true))
    assert_equal "classique", essai.first[:calibration]
  end

  # Le pire permis : les mêmes sons des milliers de fois (la recherche de
  # répétitions croît comme le carré des occurrences). Mots de 12 lettres :
  # au-delà de 16, claudel refuserait des mots soudés (Claudel::HorsDePortee).
  PATHOLOGIQUE = Array.new(40) { ([ "a" * 12 ] * 20).join(" ") }.freeze

  test "une analyse trop longue est interrompue, et l'analyseur reste juste après" do
    analyseur = Analyseur.new(duree_max: 0.3)
    attendu = analyseur.analyser(requete(POEME))
    debut = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(Analyseur::TropLongue) { analyseur.analyser(requete(PATHOLOGIQUE)) }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - debut, :<, 1.5
    assert_equal attendu, analyseur.analyser(requete(POEME))
  end

  # L'interruption ne doit pas être une StandardError : le « rescue » passe-
  # partout d'une bibliothèque la retiendrait, et l'analyse continuerait
  # (scansion ≤ 4.7.0 y perdait en plus son backend espeak pour de bon).
  test "l'interruption d'une analyse trop longue traverse un rescue StandardError" do
    analyseur = Analyseur.new(duree_max: 0.1)
    retenue = false
    assert_raises(Analyseur::TropLongue) do
      analyseur.send(:sous_verrou, 0.1) do
        sleep 2
      rescue StandardError
        retenue = true
      end
    end
    refute retenue
  end

  # Un long poème jamais vu, interrompu en pleine phonétisation : le backend
  # d'espeak (phonemizer_ffi) doit rester celui de scansion.
  test "une analyse interrompue pendant la phonétisation laisse espeak en état" do
    lignes = Exemples.tous.flat_map { _1[:texte].lines.map(&:strip) }.reject(&:empty?).uniq
    ancien = Scansion.cache_lignes
    5.times do |k|
      Scansion.cache_lignes = Scansion::CacheLignes.new(max: 10_000)
      Phonemizer.clear_cache
      analyseur = Analyseur.new(duree_max: 0.03 + k * 0.01, cache_max: 0)
      assert_raises(Analyseur::TropLongue) { analyseur.analyser(requete(lignes.shuffle(random: Random.new(k)).first(200))) }
      refute Scansion.instance_variable_get(:@ffi_unavailable), "backend FFI écarté au tour #{k}"
    end
  ensure
    Scansion.cache_lignes = ancien
  end

  test "la durée passée sous le verrou est relevée, interruption comprise" do
    analyseur = Analyseur.new(duree_max: 0.3)
    Analyseur.prendre_duree_ms
    assert_raises(Analyseur::TropLongue) { analyseur.analyser(requete(PATHOLOGIQUE)) }
    assert_operator Analyseur.prendre_duree_ms, :>=, 300
    assert_equal 0, Analyseur.prendre_duree_ms
  end

  test "analyses simultanées depuis plusieurs threads : mêmes résultats qu'une à une" do
    analyseur = Analyseur.new(cache_max: 0) # sinon le cache répondrait
    poemes = [ POEME, [ "Les sanglots longs", "Des violons", "De l'automne" ], [ "Heureux qui, comme Ulysse, a fait un beau voyage," ] ]
    attendus = poemes.map { |p| analyseur.analyser(requete(p)) }
    obtenus = Array.new(24) { |i| Thread.new { [ i % 3, analyseur.analyser(requete(poemes[i % 3])) ] } }.map(&:value)
    obtenus.each { |i, r| assert_equal attendus[i], r }
  end

  # Entrées permises mais absurdes : jamais d'exception autre que
  # TropLongue ou un refus de claudel (HorsDePortee : mots soudés), jamais
  # au-delà de la durée permise.
  [
    [ "ponctuation seule", ".,;:!?…'’«»()[]/*-— " * 5 ],
    [ "consonnes", ("bcdfghjklmnpqrstvwxz" * 2 + " ") * 7 ],
    [ "voyelles", ("aeiouyéèêàâîôûœæ" * 2 + " ") * 8 ],
    [ "apostrophes", ("l'" * 20 + " ") * 7 ],
    [ "traits d'union", ("a-" * 20 + " ") * 7 ],
    [ "majuscules", "ÉTÉ ŒIL ÂME " * 20 ],
    [ "chiffres romains", "XIV MCM LXXX " * 20 ],
    [ "chiffres", "777 " * 75 ],
    [ "chiffres collés", "1" * 300 ],
    [ "espaces", "a" + " " * 298 + "b" ],
    [ "mots outils", "le la les de du des à au " * 10 ],
    [ "guillemets et tirets", "— « — » — “ ” ‘ ’ — " * 10 ]
  ].each do |nom, ligne|
    test "entrée absurde permise : #{nom}" do
      ligne = ligne[0, RequeteAnalyse::CARACTERES_PAR_VERS]
      [ [ ligne ], Array.new(10, ligne) ].each do |lignes|
        analyseur = Analyseur.new(duree_max: 4)
        resultat = analyseur.analyser(requete(lignes))
        analyseur.apport(requete(lignes, line: 0, apport: true))
        assert resultat[:empty] || resultat[:verses].is_a?(Array)
      rescue Analyseur::TropLongue, Claudel::HorsDePortee
        pass
      end
    end
  end

  # Mots soudés : claudel refuse le poème (422). Le refus vient avant toute
  # scansion, détection du régime comprise : aucun vers n'entre dans le cache
  # des lignes de scansion.
  test "poème en mots soudés : refusé avant toute scansion, à l'analyse comme à l'essai de versions" do
    soude = [ "Dormirdanstonlitlongtemps jenrêvedepuisdesnuits", "Depuisquelquetempsjenrêve toujours" ]
    ancien = Scansion.cache_lignes
    Scansion.cache_lignes = cache = Scansion::CacheLignes.new(max: 100)
    analyseur = Analyseur.new
    erreur = assert_raises(Claudel::HorsDePortee) { analyseur.analyser(requete(soude)) }
    assert_match(/mots soudés \(3 mots/, erreur.message)
    assert_raises(Claudel::HorsDePortee) do
      analyseur.variantes(RequeteAnalyse.new({ "lines" => soude, "line" => 1,
                                               "candidates" => [ "Depuisquelquetempsjenrêve encore" ] }, variantes: true))
    end
    assert_equal 0, cache.size
    analyseur.analyser(requete(POEME)) # témoin : un poème lu remplit ce cache
    assert_operator cache.size, :>, 0
  ensure
    Scansion.cache_lignes = ancien
  end

  # claudel 1.5 : un mot et son composé se comptent à ×0,7, le même mot à ×0,1.
  test "paires comptées moins : un composé se distingue du même mot" do
    lignes = [ "La raison dort dans la maison,", "la déraison veille,", "le corbeau tire la corde." ]
    paires = Analyseur.new.analyser(requete(lignes))[:repetitions].flat_map do |rep|
      rep[:pairs].map { |p| [ rep[:occurrences].values_at(p[:a], p[:b]).map { _1[:word].downcase }, p ] }
    end
    compose = paires.select { |mots, _| mots.sort == %w[déraison raison] }.map(&:last)
    assert_not_empty compose
    assert_equal [ [ 0.7, "compose" ] ], compose.map { [ _1[:facteur_mot], _1[:lien_mot] ] }.uniq
    meme = paires.select { |mots, _| mots == %w[la la] }.map(&:last)
    assert_not_empty meme
    assert_equal [ [ 0.1, "meme" ] ], meme.map { [ _1[:facteur_mot], _1[:lien_mot] ] }.uniq
    entieres = paires.map(&:last).select { _1[:facteur_mot] == 1 }
    assert_not_empty entieres
    assert_equal [ nil ], entieres.map { _1[:lien_mot] }.uniq
  end

  test "nombres en chiffres : lus en lettres, sons rattachés aux chiffres, vers inchangé" do
    vers = "Le soir de mes 41 ans"
    v = Analyseur.instance.analyser(requete([ vers ]))[:verses].first
    assert_equal %w[lə swaʁ də me ka ʁɑ̃t e œ̃ nɑ̃], v[:syllables].map { _1[:text] }
    chiffres = [ vers.index("41"), vers.index("41") + 2 ]
    assert_equal %w[quarante et un], v[:words].select { [ _1[:from], _1[:to] ] == chiffres }.map { _1[:surface] }
    # les phones de « quarante et un », n de liaison compris, s'écrivent « 41 » ; le ɑ̃ final, « ans »
    lettres = v[:syllables][4..8].flat_map { _1[:letters] }
    assert_equal [ chiffres ] * 8, lettres[0..-2]
    assert_equal [ vers.index("ans"), vers.index("ans") + 2 ], lettres.last
  end

  test "nombres : tous lus dans le poème de l'auteur, fin de vers et 4 chiffres compris" do
    vers = Analyseur.instance.analyser(requete([ "Il a 30 ans, j'en ai 40,", "il a fait 5000 pas", "c'est 1h23" ],
                                               mode: "contemporain"))[:verses]
    assert_equal %w[ka ʁɑ̃t], vers[0][:syllables].last(2).map { _1[:text] }
    assert_includes vers[1][:words].map { _1[:surface] }, "mille"
    assert_equal %w[une heure vingt-trois], vers[2][:words].last(3).map { _1[:surface] }
    assert_equal :prudente, Scansion::Nombres.lecture # rien ne reste après l'analyse
  end

  test "signe % : accepté, lu « pour cent », sons rattachés au nombre et à son signe" do
    vers = "Il a raison à 50 % ce soir"
    v = Analyseur.instance.analyser(requete([ vers, "le signe % seul" ], mode: "contemporain"))[:verses]
    assert_equal %w[sɛ̃ kɑ̃t puʁ sɑ̃], v[0][:syllables][5..8].map { _1[:text] }
    signe = [ vers.index("50"), vers.index("%") + 1 ]
    assert_equal %w[cinquante pour cent], v[0][:words].select { [ _1[:from], _1[:to] ] == signe }.map { _1[:surface] }
    assert_equal %w[pour cent], v[1][:words].select { [ _1[:from], _1[:to] ] == [ 9, 10 ] }.map { _1[:surface] }
    # la lecture affichée, renvoyée telle quelle (clic sur une syllabe), est acceptée
    relue = Analyseur.instance.analyser(requete([ vers ], mode: "contemporain",
                                                transcriptions: { vers => v[0][:reading] }))[:verses]
    assert_equal v[0][:syllables].map { _1[:text] }, relue[0][:syllables].map { _1[:text] }
  end

  test "lectures corrigées absurdes : acceptées, sans erreur" do
    [ "-----", "ˈˈˈ", "a", "ʁʁʁʁ-ʃʃʃ", "ɑ̃-" * 30 ].each do |lue|
      resultat = Analyseur.instance.analyser(requete([ "Mon enfant" ], transcriptions: { "Mon enfant" => lue }))
      assert resultat[:empty] || resultat[:verses].is_a?(Array), lue
    end
  end

  test "lecture corrigée avec accents et groupes : relire la lecture calculée ne change rien, effacer un | fusionne" do
    analyseur = Analyseur.instance
    vers = [ "Mon enfant, ma sœur," ]
    calcule = analyseur.analyser(requete(vers))[:verses].first
    assert_includes calcule[:reading], "|"
    relu = analyseur.analyser(requete(vers, transcriptions: { vers.first => calcule[:reading] }))[:verses].first
    assert_equal calcule[:signature], relu[:signature]
    assert relu[:impose]

    # sans « | », un seul groupe ; avec les accents de diction, l'accent de
    # groupe suit la fin du groupe : une seule mesure
    fusionne = analyseur.analyser(requete(vers, transcriptions: { vers.first => calcule[:reading].delete("|") }))
    v = fusionne[:verses].first
    refute_includes v[:reading], "|"
    assert_equal [ 3, 2 ], calcule[:signature]
    assert_equal [ 5 ], v[:signature]
  end

  test "vers de 14 en vers contemporain : césure 7//7 quand un groupe y finit, aucune sinon" do
    skip "scansion sans CESURES_TOUS_REGIMES (publiée jusqu'à 4.10.0)" unless Scansion::Accents.const_defined?(:CESURES_TOUS_REGIMES)
    vers = "et je ne sais plus si c'est pour préparer un biberon"
    lue = "ˈe-ʒə-nə-sɛ-ˈply-si-ˈsɛ |-puʁ-pʁe-ˈpa-ʁe-ˈœ̃-bi-ˈbʁɔ̃"
    v = Analyseur.instance.analyser(requete([ vers ], mode: "contemporain", transcriptions: { vers => lue }))[:verses].first
    assert_equal 14, v[:count]
    assert_equal 6, v[:cesure]
    traversee = Analyseur.instance.analyser(requete([ vers ], mode: "contemporain",
                                                     transcriptions: { vers => lue.delete("|") }))[:verses].first
    assert_nil traversee[:cesure]
    alexandrin = Analyseur.instance.analyser(requete([ "Mon enfant, ma sœur, songe à la douceur d'aller" ],
                                                      mode: "contemporain"))[:verses].first
    assert_nil alexandrin[:cesure] # 6//6 et 4//4 restent au vers classique
  end

  # L'éditeur nomme le vers d'une lecture corrigée par son texte sans
  # espaces autour, insécables comprises (trim de JavaScript).
  test "espaces insécables autour d'un vers : ôtées comme dans l'éditeur" do
    lecture = "la-ˈmɛʁ |-ɛ-ˈbɛl"
    lignes = [ "\u00A0\u00A0la mer est belle\u202F", "\u00A0", "  la mer est belle" ]
    res = Analyseur.instance.analyser(requete(lignes, mode: "contemporain", transcriptions: { "la mer est belle" => lecture }))
    assert_equal [ 0, 2 ], res[:verses].map { _1[:line] } # la ligne d'insécables est une ligne vide
    assert res[:verses].all? { _1[:impose] && _1[:reading] == lecture }
    res[:verses].each do |v| # les mots restent à leur place dans la ligne de l'éditeur
      assert_equal %w[la mer est belle], v[:words].map { |w| lignes[v[:line]][w[:from]...w[:to]] }
    end
    assert_equal({ "la mer est belle" => lecture },
                 requete([ "x" ], transcriptions: { "\u00A0la mer est belle\u2009 " => lecture }).transcriptions)
  end

  test "apport de chaque vers et motifs rythmiques" do
    res = Analyseur.instance.analyser(requete([ "la belle rose", "la rose est belle", "la rose belle" ],
                                              calibration: "none"))
    apports = res[:verses].map { _1[:apport] }
    assert apports.all? { _1[:value] >= 0 }
    assert_in_delta res[:score], apports.sum { _1[:value] }, 1e-9 # sans calibration, les parts font le score
    res[:criteria].each do |c|
      assert_in_delta c[:raw], apports.sum { _1[:criteria][c[:key]] }, 1e-9
    end
    rythme = res[:criteria].find { _1[:key] == :motifs_rythmiques }
    assert_in_delta rythme[:raw], res[:rhythm].sum { _1[:total] }, 1e-9
    assert res[:rhythm].all? { _1[:id].match?(/\Am\d+\z/) && _1[:verses].all? { |v| v.between?(0, 2) } }
  end

  test "poids par défaut selon le régime quand on n'en envoie pas, poids envoyés sinon" do
    vers = [ "Mon enfant, ma sœur,", "Songe à la douceur" ]
    poids = ->(**p) { Analyseur.instance.analyser(requete(vers, **p))[:criteria].to_h { [ _1[:key], _1[:weight] ] } }
    assert_equal({ rimes: 0.5, echos: 1.0, insistances: 0.5, motifs_rythmiques: 1.0 }, poids.(mode: "contemporain"))
    assert_equal({ rimes: 1.0, echos: 0.5, insistances: 0.5, motifs_rythmiques: 1.0 }, poids.(mode: "classique"))
    assert_equal 2.0, poids.(mode: "contemporain", weights: { "rimes" => 2 })[:rimes]
  end

  test "cache : la même demande ne refait rien, une autre demande si" do
    analyseur = Analyseur.new
    premiere = analyseur.analyser(requete(POEME))
    assert_equal "miss", Analyseur.prendre_cache
    Analyseur.prendre_duree_ms # remis à zéro
    assert_same premiere, analyseur.analyser(requete(POEME))
    assert_equal "hit", Analyseur.prendre_cache
    assert_equal 0, Analyseur.prendre_duree_ms # rien sous le verrou

    [ { weights: { "rimes" => 2 } }, { calibration: "classique" }, { mode: "contemporain" }, { registre: "parle" },
      { transcriptions: { POEME.first => "mɔ̃-nɑ̃-fɑ̃-ma-sœʁ" } } ].each do |autre|
      analyseur.analyser(requete(POEME, **autre))
      assert_equal "miss", Analyseur.prendre_cache, autre.inspect
    end
    analyseur.analyser(requete(POEME + [ "Aimer à loisir" ]))
    assert_equal "miss", Analyseur.prendre_cache
  end

  test "cache des lignes de scansion : mêmes réponses avec et sans, au fil de modifications" do
    lignes = Exemples.parametres(Exemples.tous.first)["lines"]
    versions = [ lignes ]
    3.times { |k| versions << versions.last.dup.tap { |l| l[k * 2] = "#{l[k * 2]} encore" } }
    reponses = lambda do
      analyseur = Analyseur.new(cache_max: 0)
      versions.map { |v| JSON.generate(analyseur.analyser(requete(v))) }
    end
    avant = Scansion.cache_lignes
    Scansion.cache_lignes = Scansion::CacheLignes.new(max: 10_000)
    avec = reponses.call
    assert_operator Scansion.cache_lignes.size, :>, lignes.size
    Scansion.cache_lignes = nil
    assert_equal reponses.call, avec
  ensure
    Scansion.cache_lignes = avant
  end

  test "cache borné : la demande la moins récente sort d'abord" do
    analyseur = Analyseur.new(cache_max: 2)
    a, b, c = [ "Le ciel est bleu" ], [ "La mer est grise" ], [ "Le vent est doux" ]
    [ a, b, a, c ].each { analyseur.analyser(requete(_1)) } # b est la moins récente
    analyseur.analyser(requete(a))
    assert_equal "hit", Analyseur.prendre_cache
    analyseur.analyser(requete(b))
    assert_equal "miss", Analyseur.prendre_cache
  end

  test "apport d'un vers : score du poème moins score du poème sans lui, calculé une fois" do
    analyseur = Analyseur.new
    res = analyseur.analyser(requete(POEME, calibration: "classique"))
    apport = analyseur.apport(requete(POEME, calibration: "classique", line: 3, apport: true))
    assert_equal "miss", Analyseur.prendre_cache

    cal = Claudel::Calibration.charger(File.join(Gem.loaded_specs.fetch("claudel").full_gem_path, "data/calibration_classique.json"))
    vers = POEME.reject(&:empty?)
    poeme = Claudel.analyser(vers, mode: res[:mode])
    sans = Claudel.score(poeme.first(2), config: { calibration: cal })
    assert_equal 3, apport[:line]
    assert_in_delta res[:score] - sans.score, apport[:delta], 1e-9
    assert_equal res[:criteria].map { _1[:key] }.sort, apport[:criteria].keys.sort

    assert_same apport, analyseur.apport(requete(POEME, calibration: "classique", line: 3, apport: true))
    assert_equal "hit", Analyseur.prendre_cache
    assert_nil analyseur.apport(requete(POEME, calibration: "classique", line: 2, apport: true)) # ligne vide
    assert_nil analyseur.apport(requete([ "Le ciel est bleu" ], line: 0, apport: true)) # un seul vers
  end

  # Ôter le seul vers qui a des sons laisse un poème sans score : pas
  # d'apport chiffré, et pas d'erreur (TypeError avant le 2026-12-19).
  test "apport du seul vers sonore : nil, en tout et par critère" do
    apport = Analyseur.new.apport(requete([ "Mon enfant, ma sœur,", "— !" ], line: 0, apport: true))
    assert_equal 0, apport[:line]
    assert_nil apport[:delta]
    assert apport[:criteria].values.all?(&:nil?)
  end

  test "préchauffage : chaque exemple en cache, à demeure, tel que l'éditeur le demande" do
    analyseur = Analyseur.new(cache_max: 1)
    journal = Logger.new(StringIO.new)
    assert_operator analyseur.prechauffer(journal: journal), :>, 0
    [ [ "Le ciel est bleu" ], [ "La mer est grise" ] ].each { analyseur.analyser(requete(_1)) }
    Exemples.tous.each do |ex|
      analyseur.analyser(RequeteAnalyse.new(Exemples.parametres(ex)))
      assert_equal "hit", Analyseur.prendre_cache, ex[:titre]
      analyseur.apport(RequeteAnalyse.new(Exemples.parametres(ex).merge("line" => 0), apport: true))
      assert_equal "hit", Analyseur.prendre_cache, ex[:titre]
    end
  end

  # Accents de diction : l'atelier lit toujours avec eux, comme les
  # calibrations livrées de claudel ; la lecture et les syllabes les marquent.
  test "accents de diction : toujours placés, marqués dans la lecture et les syllabes" do
    vers = [ "La même matinée dans la France entière", "Et puis tu deviens vieux sans le savoir" ]
    avec = Analyseur.new.analyser(requete(vers, mode: "contemporain"))
    assert_includes avec[:verses].first[:reading], "ˌ"
    assert avec[:verses].flat_map { |v| v[:syllables] }.any? { |s| s[:stress] == "diction" }
    # mesures fines (ˌ comptés) seulement là où elles diffèrent
    coupe = avec[:verses].find { |v| v[:mesures_diction] }
    assert coupe
    assert_equal coupe[:signature], coupe[:mesures_diction].map(&:sum)
    assert_kind_of Float, coupe[:gain_diction]
  end
end
