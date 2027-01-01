# frozen_string_literal: true

require "timeout"

# Transforme les lignes de l'éditeur en une analyse prête pour JSON : scores
# par critère, syllabes/accents/groupes de chaque vers, et répétitions
# reportées sur des plages de caractères du texte de l'éditeur.
#
# Ni bibliothèque de poèmes ni calibrations sur disque : seulement les trois
# calibrations livrées avec claudel. Les paramètres arrivent déjà vérifiés et
# nettoyés (RequeteAnalyse) ; les clés JSON sont celles qu'attend
# app/javascript/editeur.js.
#
# Une seule instance par processus (Analyseur.instance), et une analyse à la
# fois, sous un verrou : l'analyse est du calcul pur (un thread de plus ne
# l'accélère pas), sa durée est bornée et comptée, et les caches de scansion
# et de claudel ne s'écrivent ainsi que d'un thread. Pour analyser en
# parallèle, Puma tourne en plusieurs workers (processus). Les calibrations
# sont chargées une fois, à la création, puis figées.
#
# Cache des analyses : chaque processus garde ses dernières analyses
# (CACHE_MAX, les moins récemment demandées sortent d'abord), sous la clé de
# la demande (RequeteAnalyse#cle). La même demande ne refait aucun calcul ;
# l'apport d'un vers (#apport) reprend l'analyse du cache. #prechauffer y met
# les poèmes d'exemple au démarrage d'un worker (config/puma.rb), à demeure :
# les analyses de chaque pause de frappe ne les font pas sortir. Le cache a
# son propre verrou : une réponse en cache n'attend pas l'analyse d'un autre.
# Mémoire (mesuré le 2026-12-03) : ≈ 2 Mo par exemple, ≈ 7 Mo pour un poème de
# 200 vers (le maximum).
class Analyseur
  ETIQUETTES_CRITERES = {
    rimes: "Rimes et rimes internes",
    echos: "Échos de syllabes",
    insistances: "Assonances et allitérations",
    motifs_rythmiques: "Motifs rythmiques"
  }.freeze

  # Anciennes clés de critères (poids et calibrations importées d'avant le
  # changement de nom), lues sous leur nom d'aujourd'hui.
  ANCIENNES_CLES_CRITERES = { patterns_rythmiques: :motifs_rythmiques }.freeze

  FICHIERS_CALIBRATION = {
    "reference" => "calibration.json",
    "moderne" => "calibration_moderne.json",
    "classique" => "calibration_classique.json"
  }.freeze

  # Nom et corpus de chaque calibration, dits dans les réglages. Rien de
  # compté ici : le nombre d'unités vient du fichier (Calibration#n) ; le
  # nombre d'auteurs, que rien ne recompte quand claudel refait ses
  # calibrations, n'est plus dit (il l'est dans data/README.md de claudel).
  INFOS_CALIBRATION = {
    "reference" => { label: "Contemporain (nés depuis 1920)",
                     corpus: "vers libre de poètes nés depuis 1920 ou d'âge inconnu : diverses revues en ligne " \
                             "(2012–2026) et recueils",
                     unit: "poèmes ou morceaux" },
    "moderne" => { label: "Moderne, vers libre (nés 1840–1919)",
                   corpus: "vers libre de poètes nés de 1840 à 1919, du symbolisme (Krysinska, Kahn, Laforgue, " \
                           "Apollinaire…) à l'après-guerre",
                   unit: "poèmes ou morceaux" },
    "classique" => { label: "Classique, vers mesuré",
                     corpus: "vers mesuré ou rimé du domaine public, XVIe–XXe s., théâtre compris : corpus Malherbə " \
                             "(Caen, CC BY-NC-SA) et Wikisource (CC BY-SA)",
                     unit: "poèmes ou morceaux" }
  }.freeze

  # « auto » : la calibration du régime détecté (CALIBRATION_PAR_REGIME).
  # « importee » : calibration personnelle envoyée avec la demande
  # (CalibrationImportee), jamais gardée sur le serveur.
  CALIBRATIONS = (%w[auto] + FICHIERS_CALIBRATION.keys + %w[none importee]).freeze

  # Calibration « auto » : le vers mesuré se compare au corpus classique,
  # tout autre au corpus contemporain. La calibration moderne (vers libre de
  # poètes nés de 1840 à 1919) ne se choisit qu'à la main : rien dans le texte
  # ne distingue son époque.
  CALIBRATION_PAR_REGIME = { classique: "classique", contemporain: "reference" }.freeze
  REPETITIONS_MAX = 80

  # Analyse interrompue au-delà de sa durée permise (503).
  class TropLongue < StandardError; end

  # Durée permise d'une analyse, verrou obtenu (l'attente ne compte pas) ;
  # un essai de versions a le double pour l'ensemble de ses candidats. Un
  # poème réel de 200 vers prend ≈ 1,5 s ; les cas pathologiques (mêmes sons
  # répétés des milliers de fois : la recherche de répétitions croît comme
  # le carré des occurrences) dépassent 10 s.
  #
  # Timeout n'interrompt pas un appel C : espeak finit le morceau en cours
  # (quelques millisecondes), puis l'exception part. Les caches de scansion,
  # claudel et phonemizer_ffi s'écrivent en une affectation, et les verrous
  # se libèrent par ensure : une interruption ne laisse pas d'état à moitié
  # écrit. L'interruption n'est pas une StandardError (voir sous_verrou).
  DUREE_MAX = Float(ENV.fetch("ATELIER_DUREE_MAX_ANALYSE", "4"))

  # Analyses gardées par processus, exemples préchauffés non compris (0 : pas
  # de cache).
  CACHE_MAX = Integer(ENV.fetch("ATELIER_CACHE_ANALYSES", "16"))

  # Une analyse en cache : la réponse JSON, et de quoi calculer l'apport d'un
  # vers sans réanalyser (+apports+ : ligne -> apport déjà calculé).
  Entree = Struct.new(:reponse, :poem, :config, :result, :verses, :apports)

  @creation = Mutex.new

  # L'instance du processus, créée au premier appel.
  def self.instance
    @instance || @creation.synchronize { @instance ||= new }
  end

  # @param duree_max [Float] durée permise d'une analyse, en secondes
  # @param cache_max [Integer] analyses gardées (0 : aucune)
  def initialize(duree_max: DUREE_MAX, cache_max: CACHE_MAX)
    @duree_max = duree_max
    @verrou = Mutex.new
    @cache_max = cache_max
    @cache = {}
    @a_demeure = {} # exemples préchauffés : jamais sortis
    @verrou_cache = Mutex.new
    @calibrations = FICHIERS_CALIBRATION.to_h do |nom, fichier|
      [ nom, Claudel::Calibration.charger(File.join(dossier_donnees_claudel, fichier)) ]
    end.freeze
  end

  # @param req [RequeteAnalyse]
  # @return [Hash] la réponse de /api/analyse
  def analyser(req)
    entree, en_cache = entree_pour(req)
    Thread.current[:atelier_cache] = en_cache ? "hit" : "miss"
    entree.reponse
  end

  # Apport du vers req.ligne : score du poème − score du poème sans lui, par
  # critère aussi. Demandé à part (/api/apport) : c'est un second score du
  # poème entier, que l'affichage de l'analyse n'attend pas.
  # @param req [RequeteAnalyse] (apport: true)
  # @return [Hash, nil] { line:, delta:, criteria: } ; nil pour une ligne
  #   vide ou un poème d'un seul vers
  def apport(req)
    entree, en_cache = entree_pour(req)
    connu, calcule = @verrou_cache.synchronize { [ entree.apports.key?(req.ligne), entree.apports[req.ligne] ] }
    Thread.current[:atelier_cache] = en_cache && connu ? "hit" : "miss"
    return calcule if connu

    calcule = entree.poem &&
              sous_verrou(@duree_max) { apport_du_vers(req.ligne, entree.verses, entree.poem, entree.config, entree.result) }
    @verrou_cache.synchronize { entree.apports[req.ligne] = calcule }
    calcule
  end

  # Analyse chaque poème d'exemple comme l'éditeur le demande en l'ouvrant
  # (Exemples.parametres), et l'apport de son premier vers : le processus est
  # chaud et les exemples sont en cache, à demeure (hors de CACHE_MAX). Une
  # erreur est notée, jamais levée (un worker doit démarrer).
  # @return [Integer] durée totale, en millisecondes
  def prechauffer(journal: Rails.logger)
    debut = Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)
    Exemples.tous.each do |ex|
      params = Exemples.parametres(ex)
      req = RequeteAnalyse.new(params)
      analyser(req)
      @verrou_cache.synchronize do
        entree = @cache.delete(req.cle)
        @a_demeure[req.cle] = entree if entree
      end
      apport(RequeteAnalyse.new(params.merge("line" => 0), apport: true))
    rescue StandardError => e
      journal.warn("préchauffage : #{ex[:titre]} : #{e.class} : #{e.message}")
    end
    (Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond) - debut).tap do |ms|
      journal.info("préchauffage : #{Exemples.tous.size} exemples en #{ms} ms")
    end
  end

  # Score du poème pour chaque texte candidat mis à la ligne req.ligne.
  # @param req [RequeteAnalyse]
  def variantes(req)
    sous_verrou(2 * @duree_max) do
      req.candidats.map do |cand|
        essai = req.lignes.dup
        essai[req.ligne] = cand
        verses = vers_de(essai)
        next { text: cand, empty: true } if verses.empty?

        texts = verses.map(&:last)
        verifier_portee(texts)
        mode = resoudre_mode(req.mode, texts)
        poem = Claudel.analyser(texts, mode: mode, registre: registre(req, mode),
                                       transcriptions: imposees(req, texts))
        calibration = calibration_effective(req, mode)
        result = Claudel.score(poem, config: reglages_score(req, calibration))
        vi = verses.index { |(li, _)| li == req.ligne }
        verse = vi && poem[vi]
        sig = verse && Scansion::Rythme.signature_mesures(verse)
        { text: cand, score: result.score, calibrated: result.calibre, calibration: calibration,
          criteria: valeurs_criteres(result),
          syllables: verse&.syllabes&.size, signature: sig }
      end
    end
  end

  # Calibrations proposées dans les réglages : corpus, taille, et moyenne ±
  # écart-type de la densité de chaque critère.
  def calibrations
    @calibrations.map do |nom, cal|
      INFOS_CALIBRATION.fetch(nom).merge(
        key: nom, file: FICHIERS_CALIBRATION.fetch(nom), n: cal.n,
        stats: cal.stats.to_h do |k, v|
          [ k, { label: ETIQUETTES_CRITERES.fetch(k.to_sym, k.to_s), mean: v[:moyenne], sd: v[:ecart_type] } ]
        end
      )
    end
  end

  # Millisecondes passées sous le verrou par la dernière analyse de ce thread
  # (attente exclue, interruption comprise) ; lues et remises à zéro par le
  # contrôleur pour le budget de temps (BudgetAnalyse).
  def self.prendre_duree_ms
    Thread.current[:atelier_duree_analyse_ms].tap { Thread.current[:atelier_duree_analyse_ms] = nil }.to_i
  end

  # « hit » si la dernière réponse de ce thread venait du cache, « miss »
  # sinon (en-tête X-Atelier-Cache) ; remis à zéro.
  def self.prendre_cache
    Thread.current[:atelier_cache].tap { Thread.current[:atelier_cache] = nil }
  end

  private

  def sous_verrou(duree, &bloc)
    @verrou.synchronize do
      debut = Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)
      begin
        # Sans classe d'erreur : Timeout interrompt alors le bloc par une
        # exception qui n'est pas une StandardError, et qu'aucun « rescue »
        # d'une bibliothèque ne retient. Lancée telle quelle, TropLongue était
        # prise par scansion (≤ 4.7.0) pour une panne d'espeak : l'analyse
        # continuait, et le worker gardait son backend écarté jusqu'à son
        # redémarrage (500 à chaque analyse, l'image n'ayant pas d'autre espeak).
        Timeout.timeout(duree) { tous_les_nombres(&bloc) }
      rescue Timeout::Error
        raise TropLongue, "analyse trop longue : plus de #{duree} s"
      ensure
        Thread.current[:atelier_duree_analyse_ms] =
          Thread.current[:atelier_duree_analyse_ms].to_i + Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond) - debut
      end
    end
  end

  # Le poème est tapé par son auteur : scansion lit tous ses nombres en
  # chiffres (« j'en ai 40, », « 5000 », « en 1852 »), et non seulement ceux
  # qu'elle lit sans risque dans un texte récolté (Scansion::Nombres, règle
  # 2.1 f). Pour tout le bloc : détection du régime, analyse, variantes.
  #
  # Toujours avec les accents de diction : scansion les place et lit « ˌ »
  # dans les lectures, l'accent de groupe suit son groupe. Les calibrations
  # livrées de claudel sont faites avec eux ; sans eux, un poème serait
  # comparé à des normes lues autrement (test/services/jointures_test.rb).
  def tous_les_nombres(&bloc) = Scansion.avec_nombres(:tous) { Scansion.avec_diction(&bloc) }

  # L'entrée du cache pour req, calculée et gardée si elle n'y est pas. Deux
  # demandes identiques simultanées peuvent la calculer toutes deux.
  # @return [Array(Entree, Boolean)] l'entrée, et vrai si elle était en cache
  def entree_pour(req)
    cle = req.cle
    entree = lire_cache(cle)
    return [ entree, true ] if entree

    entree = sous_verrou(@duree_max) { analyser_sans_verrou(req) }
    ecrire_cache(cle, entree)
    [ entree, false ]
  end

  def lire_cache(cle)
    @verrou_cache.synchronize do
      next @a_demeure[cle] if @a_demeure.key?(cle)

      entree = @cache.delete(cle)
      @cache[cle] = entree if entree # en dernier : la plus récemment demandée
      entree
    end
  end

  def ecrire_cache(cle, entree)
    return if @cache_max <= 0

    @verrou_cache.synchronize do
      @cache.delete(cle)
      @cache[cle] = entree
      @cache.shift while @cache.size > @cache_max
    end
  end

  def analyser_sans_verrou(req)
    lines = req.lignes
    verses = vers_de(lines)
    if verses.empty?
      return Entree.new({ empty: true, verses: [], criteria: [], repetitions: [], rhymes: [], rhythm: [] }, nil, nil, nil, nil, {})
    end

    texts = verses.map(&:last)
    verifier_portee(texts)
    mode = resoudre_mode(req.mode, texts)
    lues = imposees(req, texts)
    poem = Claudel.analyser(texts, mode: mode, registre: registre(req, mode), transcriptions: lues)
    calibration = calibration_effective(req, mode)
    config = reglages_score(req, calibration)
    result = Claudel.score(poem, config: config)

    verse_data, syl_end = construire_vers(poem, verses, lines, lues)
    ajouter_apports(verse_data, result)
    reponse = {
      mode: mode,
      requested_mode: req.mode,
      calibration: calibration,
      score: result.score,
      calibrated: result.calibre,
      percentile: result.centile,
      total_phones: result.total_phones,
      criteria: liste_criteres(result),
      verses: verse_data,
      repetitions: repetitions_generales(result),
      rhymes: repetitions_positionnelles(result, syl_end),
      rhythm: motifs_rythmiques(result)
    }
    Entree.new(reponse, poem, config, result, verses, {})
  end

  # [[indice_de_ligne_dans_l_editeur, texte_sans_espaces_autour], ...] pour
  # les lignes non vides (espaces insécables comprises, comme dans l'éditeur)
  def vers_de(lines)
    lines.each_with_index.filter_map do |text, i|
      stripped = RequeteAnalyse.sans_marges(text)
      [ i, stripped ] unless stripped.empty?
    end
  end

  # Lectures corrigées à la main, par indice de vers : { texte du vers =>
  # lecture } -> { indice => lecture }.
  def imposees(req, texts)
    lues = req.transcriptions
    texts.each_with_index.filter_map do |t, i|
      lue = lues[t]
      [ i, lue ] if lue
    end.to_h
  end

  # Refuse le poème que claudel ne sait pas évaluer (mots soudés) avant toute
  # scansion : la vérification ne lit que le texte, alors que la détection
  # du régime phonétise déjà chaque vers. Claudel.score la refait ensuite sur
  # les analyses, pour rien de plus.
  # @raise [Claudel::HorsDePortee] réponse 422 (Api::BaseController)
  def verifier_portee(texts) = Claudel::Portee.verifier(texts)

  def resoudre_mode(demande, texts)
    demande == "auto" ? Scansion.detecter_mode(texts) : demande.to_sym
  end

  # Registre du vers contemporain (« parle » ou soutenu) ; sans effet en
  # classique.
  def registre(req, mode)
    mode == :contemporain && req.registre == "parle" ? :parle : :soutenu
  end

  # Calibration employée pour un poème lu dans +mode+ : celle demandée, ou
  # pour « auto » celle du régime.
  # @return [String] une clé de CALIBRATIONS, jamais « auto »
  def calibration_effective(req, mode)
    req.calibration == "auto" ? CALIBRATION_PAR_REGIME.fetch(mode, "reference") : req.calibration
  end

  def reglages_score(req, calibration)
    config = {}
    config[:poids_criteres] = req.poids unless req.poids.empty?
    cal = req.calibration_importee || @calibrations[calibration]
    config[:calibration] = cal if cal
    config
  end

  def dossier_donnees_claudel
    File.join(Gem.loaded_specs.fetch("claudel").full_gem_path, "data")
  end

  # ---- scores -----------------------------------------------------------------

  def liste_criteres(result)
    result.criteres.map do |key, d|
      { key: key, label: ETIQUETTES_CRITERES.fetch(key, key.to_s), raw: d[:brut], density: d[:densite],
        weight: d[:poids], z: d[:centre_reduit], percentile: d[:centile] }
    end
  end

  # { clé => valeur entrant dans le score combiné } (z si calibré, sinon densité)
  def valeurs_criteres(result)
    result.criteres.to_h do |key, d|
      [ key, result.calibre ? d[:centre_reduit] : d[:densite] ]
    end
  end

  # Apport d'un vers : score du poème − score du poème sans lui. Un poème
  # sans aucun son (le vers ôté était le seul à en avoir) n'a pas de score :
  # l'apport est alors nil, en tout et par critère, et l'éditeur n'affiche rien.
  def apport_du_vers(ligne, verses, poem, config, result)
    vi = verses.index { |(li, _)| li == ligne }
    return nil if vi.nil? || poem.size < 2

    without = Claudel.score(poem.reject.with_index { |_, i| i == vi }, config: config)
    with_vals = valeurs_criteres(result)
    without_vals = valeurs_criteres(without)
    { line: ligne, delta: difference(result.score, without.score),
      criteria: with_vals.to_h { |k, v| [ k, difference(v, without_vals[k]) ] } }
  end

  def difference(avec, sans) = avec && sans && avec - sans

  # ---- vers -------------------------------------------------------------------

  # Apport de chaque vers au score (Claudel : paires d'échos et de rimes
  # partagées entre leurs deux vers, insistances et motifs rythmiques entre
  # leurs occurrences) : +value+ dans l'unité du score, +criteria+ = part du
  # score brut de chaque critère.
  def ajouter_apports(verse_data, result)
    verse_data.zip(result.par_vers.to_a).each do |v, pv|
      v[:apport] = pv && { value: pv[:valeur], criteria: pv[:criteres] }
    end
  end

  # @return [Array(Array<Hash>, Hash)] données des vers, et début absolu (en
  #   phones) d'une syllabe -> indice absolu de son dernier phone (plages des rimes)
  def construire_vers(poem, verses, lines, lues = {})
    abs = 0
    syl_end = {}
    data = poem.each_with_index.map do |analysis, vi|
      line_idx = verses[vi].first
      raw = lines[line_idx]
      lead = raw[RequeteAnalyse::RETRAIT].to_s.length
      words = plages_mots(analysis, lead)
      word_of_syl = {}
      words.each_with_index do |w, wi|
        next unless w[:debut] && w[:fin]

        (w[:debut]..w[:fin]).each { |s| word_of_syl[s] = wi }
      end
      phrase = analysis.accents
      beats = analysis.temps.to_a
      diction = analysis.diction.to_a
      group_ends = analysis.groupes.filter_map(&:fin) # Groupe#fin : coupe dans un mot avant son e final comprise
      graphies = analysis.graphies
      sons = analysis.sons
      n = analysis.syllabes.size
      syllables = analysis.syllabes.each_with_index.map do |syl, i|
        phones = sons[i].phones
        start = abs
        abs += phones.size
        syl_end[start] = abs - 1
        { text: syl, phones: phones, start: start, word: word_of_syl[i],
          letters: graphies && lettres_de(graphies[i], phones, lead),
          stress: (if phrase.include?(i) then "phrase" elsif beats.include?(i) then "beat" elsif diction.include?(i) then "diction" end),
          group_end: group_ends.include?(i) && i != n - 1 }
      end
      # mesures des groupes (une par accent de groupe), celles que note le critère rythmique ;
      # avec des accents de diction ˌ, chaque mesure et ses parties (les ˌ
      # coupent aussi) et ce que les ˌ ajoutent à la régularité du vers
      sig = Scansion::Rythme.signature_mesures(analysis)
      decoupe, gain = decoupe_diction(analysis, sig) if diction.any?
      # lecture : syllabes, accents (ˈ ; ˌ de diction) et fins de groupe (|), la notation qu'on
      # corrige à la main (scansion la relit, marques comprises)
      { line: line_idx, count: n, syllables: syllables, words: words, reading: analysis.notation_temps,
        signature: sig, regularity: Scansion::Rythme.score(sig),
        mesures_diction: decoupe, gain_diction: gain,
        # syllabe après laquelle tombe la césure, comme scansion la place
        # (6//6 de l'alexandrin, 4//4 de l'octosyllabe, 7//7 du vers de 14)
        cesure: cesure_de(analysis, n, group_ends),
        avertissements: analysis.avertissements, impose: lues.key?(vi) }
    end
    [ data, syl_end ]
  end

  # Mesures fines d'un vers lu avec des accents de diction ˌ, rangées sous
  # les mesures des groupes ([4, 2, 2] et [2, 2, 2, 2] : [[2, 2], [2], [2]]),
  # et l'écart de régularité qu'elles apportent au critère rythmique, au
  # poids que claudel leur donne (poids_diction). Quand les mesures fines
  # ne tombent pas dans celles des groupes (un e resté avec son mot dans
  # les unes, en tête de la suivante dans les autres), l'écart seul.
  # @return [Array(Array<Array<Integer>>, Float), nil] nil si les ˌ ne
  #   coupent rien ; le découpage est nil si les mesures fines ne
  #   s'emboîtent pas
  def decoupe_diction(analysis, sig)
    fine = Scansion::Rythme.signature_mesures(analysis, diction: true)
    return if fine == sig

    poids = Claudel::Criteres::MotifsRythmiques::DEFAUTS.fetch(:poids_diction, 0.0)
    gain = poids * (Scansion::Rythme.score(fine) - Scansion::Rythme.score(sig))
    # écho d'un ˌ avec la mesure d'un autre groupe : compté en entier, comme claudel
    gain += (1 - poids) * Scansion::Rythme.echos_diction(analysis)
    [ emboiter(sig, fine), gain.round(1) ]
  end

  # Les mesures fines rangées sous les mesures des groupes, nil si l'une
  # d'elles en chevauche deux.
  def emboiter(sig, fine)
    reste = fine.dup
    decoupe = sig.map do |taille|
      parts = []
      parts << reste.shift while parts.sum < taille && reste.any?
      return unless parts.sum == taille

      parts
    end
    decoupe if reste.empty?
  end

  # Césure du vers : en vers classique, celle du mètre (scansion,
  # Accents::CESURES), traversée ou non par un groupe ; en vers contemporain,
  # seulement celles que scansion reconnaît dans les deux régimes (7//7 du
  # vers de 14, Accents::CESURES_TOUS_REGIMES) et quand un groupe y finit.
  def cesure_de(analysis, n, group_ends)
    return Scansion::Accents::CESURES[n] if analysis.regime == :classique

    i = Scansion::Accents::CESURES_TOUS_REGIMES[n]
    i if i && group_ends.include?(i)
  end

  # Plages de caractères (dans la ligne de l'éditeur, fin exclue) de chaque
  # token mot, d'après Token#char_debut/char_fin de scansion (positions dans le
  # vers sans espaces autour, décalées des espaces en tête de ligne).
  def plages_mots(analysis, lead)
    analysis.tokens.filter_map do |tok|
      next unless tok.nature == :mot && tok.char_debut

      { from: lead + tok.char_debut, to: lead + tok.char_fin + 1, surface: tok.surface,
        debut: tok.debut, fin: tok.fin, function: Claudel::Unites.mot_fonctionnel?(tok.surface) }
    end
  end

  # Pour chaque phone d'une syllabe, la plage de caractères (ligne de
  # l'éditeur, fin exclue) des lettres qui l'écrivent, ou nil pour un phone sans
  # lettres. nil si les morceaux ne recomposent pas la syllabe.
  def lettres_de(pieces, phones, lead)
    return nil unless pieces

    letters = pieces.flat_map do |g|
      range = g.char_debut && [ lead + g.char_debut, lead + g.char_fin + 1 ]
      Array.new(nombre_de_phones(g.phones), range)
    end
    letters.size == phones.size ? letters : nil
  end

  # Nombre de phones d'un morceau de syllabe (Scansion::Graphie#phones). Un
  # morceau d'un caractère est un phone : le cas de presque tous, qu'on ne
  # découpe pas (un morceau par phone, des milliers par analyse).
  def nombre_de_phones(morceau)
    morceau&.length == 1 ? 1 : Claudel::Phonemes.de_syllabe(morceau).size
  end

  # ---- répétitions ------------------------------------------------------------

  def repetitions_generales(result)
    reps = %i[echos insistances].flat_map { |k| result.criteres.dig(k, :repetitions) || [] }
                                .sort_by { |r| -r.total }
    reps.select { |r| r.total.positive? }.first(REPETITIONS_MAX).each_with_index.map do |rep, i|
      occ = rep.occurrences
      { id: "g#{i}", type: rep.type,
        klass: (Claudel::Phonemes.voyelle?(rep.forme) ? "voyelle" : "consonne" if rep.type == :phone),
        form: rep.forme, value: rep.valeur, total: rep.total,
        occurrences: occ.map { |u| { verse: u.vers, start: u.debut, stop: u.fin, word: u.mot } },
        pairs: rep.paires.map do |p|
          { a: occ.index { |u| u.equal?(p[:premiere]) }, b: occ.index { |u| u.equal?(p[:seconde]) },
            distance: p[:distance], proximite: p[:proximite], facteur_mot: p[:facteur_mot],
            lien_mot: lien_mots(p[:facteur_mot]), contribution: p[:contribution] }
        end }
    end
  end

  # Ce qui lie les deux mots d'une paire comptée moins (facteur_mot < 1) : un
  # mot et son composé (« raison »/« déraison », claudel 1.5 : ×penalite_compose),
  # sinon le même mot ou un dérivé. nil : deux mots distincts, comptés en entier.
  def lien_mots(facteur)
    return if facteur.nil? || facteur >= 1

    facteur == Claudel::Criteres::Echos::DEFAUTS[:penalite_compose] ? "compose" : "meme"
  end

  # Motifs du critère rythmique : vers réguliers (type « vers ») et signature
  # dominante reprise (« recurrence »), avec les indices de leurs vers.
  def motifs_rythmiques(result)
    motifs = result.criteres.dig(:motifs_rythmiques, :repetitions) || []
    motifs.select { |m| m.total.positive? }.each_with_index.map do |m, i|
      { id: "m#{i}", type: m.type, signature: m.signature, verses: m.vers, value: m.valeur, total: m.total,
        diction: m.diction ? true : false }
    end
  end

  def repetitions_positionnelles(result, syl_end)
    reps = result.criteres.dig(:rimes, :repetitions) || []
    reps.select { |r| r.total.positive? }.each_with_index.map do |rep, i|
      len = Claudel::Phonemes.de_syllabe(rep.forme).size
      occ = rep.occurrences
      { id: "r#{i}", form: rep.forme, value: rep.valeur, total: rep.total,
        occurrences: occ.map do |o|
          # claudel après la 1.2.0 donne la fin de la rime (« pa-ʒə » : /aʒ/)
          stop = o.respond_to?(:fin) ? o.fin : syl_end.fetch(o.debut, o.debut)
          { verse: o.vers, klass: o.classe, weight: o.poids, start: stop - len + 1, stop: stop, word: o.mot }
        end,
        pairs: rep.paires.map do |p|
          { a: occ.index { |u| u.equal?(p[:premiere]) }, b: occ.index { |u| u.equal?(p[:seconde]) },
            weight: p[:poids], ecart_vers: p[:ecart_vers], proximite: p[:proximite],
            contribution: p[:contribution] }
        end }
    end
  end
end
