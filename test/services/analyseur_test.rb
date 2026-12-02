require "test_helper"

class AnalyseurTest < ActiveSupport::TestCase
  POEME = [ "Mon enfant, ma sœur,", "Songe à la douceur", "", "D'aller là-bas vivre ensemble !" ].freeze

  def requete(lignes, **autres) = RequeteAnalyse.new({ "lines" => lignes, **autres.transform_keys(&:to_s) })

  # Le pire permis : les mêmes sons des milliers de fois (la recherche de
  # répétitions croît comme le carré des occurrences).
  PATHOLOGIQUE = Array.new(40) { ([ "a" * 40 ] * 7).join(" ") }.freeze

  test "une analyse trop longue est interrompue, et l'analyseur reste juste après" do
    analyseur = Analyseur.new(duree_max: 0.3)
    attendu = analyseur.analyser(requete(POEME))
    debut = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(Analyseur::TropLongue) { analyseur.analyser(requete(PATHOLOGIQUE)) }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - debut, :<, 1.5
    assert_equal attendu, analyseur.analyser(requete(POEME))
  end

  test "la durée passée sous le verrou est relevée, interruption comprise" do
    analyseur = Analyseur.new(duree_max: 0.3)
    Analyseur.prendre_duree_ms
    assert_raises(Analyseur::TropLongue) { analyseur.analyser(requete(PATHOLOGIQUE)) }
    assert_operator Analyseur.prendre_duree_ms, :>=, 300
    assert_equal 0, Analyseur.prendre_duree_ms
  end

  test "analyses simultanées depuis plusieurs threads : mêmes résultats qu'une à une" do
    analyseur = Analyseur.instance
    poemes = [ POEME, [ "Les sanglots longs", "Des violons", "De l'automne" ], [ "Heureux qui, comme Ulysse, a fait un beau voyage," ] ]
    attendus = poemes.map { |p| analyseur.analyser(requete(p)) }
    obtenus = Array.new(24) { |i| Thread.new { [ i % 3, analyseur.analyser(requete(poemes[i % 3])) ] } }.map(&:value)
    obtenus.each { |i, r| assert_equal attendus[i], r }
  end

  # Entrées permises mais absurdes : jamais d'exception autre que
  # TropLongue, jamais au-delà de la durée permise.
  [
    [ "ponctuation seule", ".,;:!?…'’«»()[]/*-— " * 5 ],
    [ "consonnes", ("bcdfghjklmnpqrstvwxz" * 2 + " ") * 7 ],
    [ "voyelles", ("aeiouyéèêàâîôûœæ" * 2 + " ") * 8 ],
    [ "apostrophes", ("l'" * 20 + " ") * 7 ],
    [ "traits d'union", ("a-" * 20 + " ") * 7 ],
    [ "majuscules", "ÉTÉ ŒIL ÂME " * 20 ],
    [ "chiffres romains", "XIV MCM LXXX " * 20 ],
    [ "espaces", "a" + " " * 298 + "b" ],
    [ "mots outils", "le la les de du des à au " * 10 ],
    [ "guillemets et tirets", "— « — » — “ ” ‘ ’ — " * 10 ]
  ].each do |nom, ligne|
    test "entrée absurde permise : #{nom}" do
      ligne = ligne[0, RequeteAnalyse::CARACTERES_PAR_VERS]
      [ [ ligne ], Array.new(10, ligne) ].each do |lignes|
        resultat = Analyseur.new(duree_max: 4).analyser(requete(lignes, focus: 0))
        assert resultat[:empty] || resultat[:verses].is_a?(Array)
      rescue Analyseur::TropLongue
        pass
      end
    end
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

    fusionne = analyseur.analyser(requete(vers, transcriptions: { vers.first => calcule[:reading].delete("|") }))
    assert_equal [ calcule[:count] ], fusionne[:verses].first[:signature]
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
    rythme = res[:criteria].find { _1[:key] == :patterns_rythmiques }
    assert_in_delta rythme[:raw], res[:rhythm].sum { _1[:total] }, 1e-9
    assert res[:rhythm].all? { _1[:id].match?(/\Am\d+\z/) && _1[:verses].all? { |v| v.between?(0, 2) } }
  end

  test "poids par défaut selon le régime quand on n'en envoie pas, poids envoyés sinon" do
    vers = [ "Mon enfant, ma sœur,", "Songe à la douceur" ]
    poids = ->(**p) { Analyseur.instance.analyser(requete(vers, **p))[:criteria].to_h { [ _1[:key], _1[:weight] ] } }
    assert_equal({ rimes: 0.5, echos: 1.0, insistances: 0.5, patterns_rythmiques: 1.0 }, poids.(mode: "contemporain"))
    assert_equal({ rimes: 1.0, echos: 0.5, insistances: 0.5, patterns_rythmiques: 1.0 }, poids.(mode: "classique"))
    assert_equal 2.0, poids.(mode: "contemporain", weights: { "rimes" => 2 })[:rimes]
  end
end
