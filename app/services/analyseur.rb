# frozen_string_literal: true

require "timeout"

# Transforme les lignes de l'éditeur en une analyse prête pour JSON : scores
# par critère, syllabes/accents/groupes de chaque vers, et répétitions
# reportées sur des plages de caractères du texte de l'éditeur.
#
# Porté de l'Atelier::Analyseur du prototype (poems/ruby/atelier), sans
# bibliothèque de poèmes ni calibrations sur disque : seulement les trois
# calibrations livrées avec claudel. Les paramètres arrivent déjà vérifiés et
# nettoyés (RequeteAnalyse) ; les clés JSON restent celles qu'attend
# app/javascript/editeur.js.
#
# Une seule instance par processus (Analyseur.instance) : libespeak-ng, appelé
# par phonemizer_ffi, garde un état global et n'est pas sûr entre threads, donc
# chaque analyse prend le verrou. Pour analyser en parallèle, Puma tourne en
# plusieurs workers (processus). Les calibrations sont chargées une fois, à la
# création, puis figées : aucune écriture partagée hors du verrou.
class Analyseur
  ETIQUETTES_CRITERES = {
    rimes: "Rimes et rimes internes",
    echos: "Échos de syllabes",
    insistances: "Assonances et allitérations",
    patterns_rythmiques: "Patterns rythmiques"
  }.freeze

  FICHIERS_CALIBRATION = {
    "reference" => "calibration.json",
    "moderne" => "calibration_moderne.json",
    "classique" => "calibration_classique.json"
  }.freeze

  INFOS_CALIBRATION = {
    "reference" => { label: "Contemporain (2012–2026)",
                     corpus: "trois revues en ligne (Lichen, Recours au poème, Ce qui reste) : 1 412 auteurs, " \
                             "20 poèmes au plus par auteur",
                     unit: "poèmes" },
    "moderne" => { label: "Moderne, vers libre (1890–1928)",
                   corpus: "vers libre du domaine public (Wikisource), surtout symboliste : Krysinska, Kahn, " \
                           "Laforgue, Apollinaire, Éluard… 17 auteurs, 30 poèmes au plus par auteur",
                   unit: "poèmes" },
    "classique" => { label: "Classique (Malherbə)",
                     corpus: "corpus Malherbə (Caen, CC BY-NC-SA), XVIIe–XXe s. : poèmes de 4 à 200 vers, " \
                             "30 au plus par auteur",
                     unit: "poèmes" }
  }.freeze

  # « importee » : calibration personnelle envoyée avec la demande
  # (CalibrationImportee), jamais gardée sur le serveur.
  CALIBRATIONS = (FICHIERS_CALIBRATION.keys + %w[none importee]).freeze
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
  # écrit.
  DUREE_MAX = Float(ENV.fetch("ATELIER_DUREE_MAX_ANALYSE", "4"))

  @creation = Mutex.new

  # L'instance du processus, créée au premier appel.
  def self.instance
    @instance || @creation.synchronize { @instance ||= new }
  end

  # @param duree_max [Float] durée permise d'une analyse, en secondes
  def initialize(duree_max: DUREE_MAX)
    @duree_max = duree_max
    @verrou = Mutex.new
    @calibrations = FICHIERS_CALIBRATION.to_h do |nom, fichier|
      [ nom, Claudel::Calibration.charger(File.join(dossier_donnees_claudel, fichier)) ]
    end.freeze
  end

  # @param req [RequeteAnalyse]
  def analyser(req)
    sous_verrou(@duree_max) { analyser_sans_verrou(req) }
  end

  # Score du poème pour chaque texte candidat mis à la ligne req.ligne.
  # @param req [RequeteAnalyse]
  def variantes(req)
    sous_verrou(2 * @duree_max) do
      config = reglages_score(req)
      req.candidats.map do |cand|
        essai = req.lignes.dup
        essai[req.ligne] = cand
        verses = vers_de(essai)
        next { text: cand, empty: true } if verses.empty?

        texts = verses.map(&:last)
        mode = resoudre_mode(req.mode, texts)
        poem = Claudel.analyser(texts, mode: mode, registre: registre(req, mode),
                                       transcriptions: imposees(req, texts))
        result = Claudel.score(poem, config: config)
        vi = verses.index { |(li, _)| li == req.ligne }
        verse = vi && poem[vi]
        sig = verse && Scansion::Rythme.signature(verse)
        { text: cand, score: result.score, calibrated: result.calibre,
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

  private

  def sous_verrou(duree, &)
    @verrou.synchronize do
      debut = Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)
      begin
        Timeout.timeout(duree, TropLongue, "analyse trop longue : plus de #{duree} s", &)
      ensure
        Thread.current[:atelier_duree_analyse_ms] =
          Thread.current[:atelier_duree_analyse_ms].to_i + Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond) - debut
      end
    end
  end

  def analyser_sans_verrou(req)
    lines = req.lignes
    verses = vers_de(lines)
    return { empty: true, verses: [], criteria: [], repetitions: [], rhymes: [], rhythm: [] } if verses.empty?

    texts = verses.map(&:last)
    mode = resoudre_mode(req.mode, texts)
    lues = imposees(req, texts)
    poem = Claudel.analyser(texts, mode: mode, registre: registre(req, mode), transcriptions: lues)
    config = reglages_score(req)
    result = Claudel.score(poem, config: config)

    verse_data, syl_end = construire_vers(poem, verses, lines, lues)
    ajouter_apports(verse_data, result)
    {
      mode: mode,
      requested_mode: req.mode,
      score: result.score,
      calibrated: result.calibre,
      percentile: (result.centile if result.respond_to?(:centile)),
      total_phones: result.total_phones,
      criteria: liste_criteres(result),
      verses: verse_data,
      repetitions: repetitions_generales(result),
      rhymes: repetitions_positionnelles(result, syl_end),
      rhythm: motifs_rythmiques(result),
      focus: apport_du_vers(req.focus, verses, poem, config, result)
    }
  end

  # [[indice_de_ligne_dans_l_editeur, texte_sans_espaces_autour], ...] pour
  # les lignes non vides
  def vers_de(lines)
    lines.each_with_index.filter_map do |text, i|
      stripped = text.strip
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

  def resoudre_mode(demande, texts)
    demande == "auto" ? Scansion.detecter_mode(texts) : demande.to_sym
  end

  # Registre du vers contemporain (« parle » ou soutenu) ; sans effet en
  # classique.
  def registre(req, mode)
    mode == :contemporain && req.registre == "parle" ? :parle : :soutenu
  end

  def reglages_score(req)
    config = {}
    config[:poids_criteres] = req.poids unless req.poids.empty?
    cal = req.calibration_importee || @calibrations[req.calibration]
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

  # Apport d'un vers : score du poème − score du poème sans lui.
  def apport_du_vers(focus, verses, poem, config, result)
    return nil if focus.nil?

    vi = verses.index { |(li, _)| li == focus }
    return nil if vi.nil? || poem.size < 2

    without = Claudel.score(poem.reject.with_index { |_, i| i == vi }, config: config)
    with_vals = valeurs_criteres(result)
    without_vals = valeurs_criteres(without)
    { line: focus, delta: result.score - without.score,
      criteria: with_vals.to_h { |k, v| [ k, v - without_vals[k] ] } }
  end

  # ---- vers -------------------------------------------------------------------

  # Apport de chaque vers au score (Claudel : paires d'échos et de rimes
  # partagées entre leurs deux vers, insistances et motifs rythmiques entre
  # leurs occurrences) : +value+ dans l'unité du score, +criteria+ = part du
  # score brut de chaque critère.
  # (claudel < 0.6 n'a ni +par_vers+ ni +centile+ : l'atelier s'en passe)
  def ajouter_apports(verse_data, result)
    return unless result.respond_to?(:par_vers)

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
      lead = raw.length - raw.lstrip.length
      words = plages_mots(analysis, lead)
      word_of_syl = {}
      words.each_with_index do |w, wi|
        next unless w[:debut] && w[:fin]

        (w[:debut]..w[:fin]).each { |s| word_of_syl[s] = wi }
      end
      phrase = analysis.accents
      beats = analysis.temps.to_a
      group_ends = analysis.groupes.filter_map(&:fin) # Groupe#fin : coupe dans un mot avant son e final comprise
      graphies = analysis.graphies
      n = analysis.syllabes.size
      syllables = analysis.syllabes.each_with_index.map do |syl, i|
        phones = Claudel::Phonemes.de_syllabe(syl)
        start = abs
        abs += phones.size
        syl_end[start] = abs - 1
        { text: syl, phones: phones, start: start, word: word_of_syl[i],
          letters: graphies && lettres_de(graphies[i], phones, lead),
          stress: (if phrase.include?(i) then "phrase" elsif beats.include?(i) then "beat" end),
          group_end: group_ends.include?(i) && i != n - 1 }
      end
      sig = Scansion::Rythme.signature(analysis)
      # lecture : syllabes, accents (ˈ) et fins de groupe (|), la notation qu'on
      # corrige à la main (scansion la relit, marques comprises)
      { line: line_idx, count: n, syllables: syllables, words: words, reading: analysis.notation_temps,
        signature: sig, regularity: Scansion::Rythme.score(sig),
        # syllabe après laquelle tombe la césure, comme scansion la place
        # (6//6 de l'alexandrin, 4//4 de l'octosyllabe, en vers classique)
        cesure: (Scansion::Accents::CESURES[n] if analysis.regime == :classique),
        avertissements: analysis.avertissements, impose: lues.key?(vi) }
    end
    [ data, syl_end ]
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
      Claudel::Phonemes.de_syllabe(g.phones).map { range }
    end
    letters.size == phones.size ? letters : nil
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
            contribution: p[:contribution] }
        end }
    end
  end

  # Motifs du critère rythmique : vers réguliers (type « vers ») et signature
  # dominante reprise (« recurrence »), avec les indices de leurs vers.
  def motifs_rythmiques(result)
    motifs = result.criteres.dig(:patterns_rythmiques, :repetitions) || []
    motifs.select { |m| m.total.positive? }.each_with_index.map do |m, i|
      { id: "m#{i}", type: m.type, signature: m.signature, verses: m.vers, value: m.valeur, total: m.total }
    end
  end

  def repetitions_positionnelles(result, syl_end)
    reps = result.criteres.dig(:rimes, :repetitions) || []
    reps.select { |r| r.total.positive? }.each_with_index.map do |rep, i|
      len = Claudel::Phonemes.de_syllabe(rep.forme).size
      occ = rep.occurrences
      { id: "r#{i}", form: rep.forme, value: rep.valeur, total: rep.total,
        occurrences: occ.map do |o|
          stop = syl_end.fetch(o.debut, o.debut)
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
