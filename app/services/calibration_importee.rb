# frozen_string_literal: true

# Calibration personnelle faite hors de l'atelier (`claudel --calibrer`) et
# importée par l'utilisateur. Rien n'est écrit sur le serveur : le navigateur
# garde la forme compacte (stats et n) et la renvoie avec chaque analyse, qui
# la revérifie.
#
# Les nombres sont bornés : un écart-type minuscule donnerait des z
# démesurés (jusqu'à l'infini, que JSON ne sait pas écrire).
class CalibrationImportee
  FICHIER_MAX = 64.kilobytes # centiles compris
  N_MAX = 10_000_000
  MOYENNE_MAX = 10.0
  ECART_TYPE_MIN = 1e-6
  ECART_TYPE_MAX = 10.0
  LOG_LONGUEUR_MAX = Math.log(1000) # longueur médiane des vers, en syllabes
  CRITERES = Analyseur::ETIQUETTES_CRITERES.keys.freeze

  Invalide = RequeteAnalyse::Invalide

  SCORE_MAX = 1000.0 # bornes des centiles du score (en écarts-types)

  attr_reader :stats, :n, :centiles_score

  # Fichier entier, tel qu'écrit par `claudel --calibrer` : vérifie aussi que
  # ses réglages de critères sont ceux de l'atelier (sinon les z ne se
  # comparent pas).
  # @param contenu [String] texte du fichier JSON
  def self.depuis_fichier(contenu)
    raise Invalide, "fichier attendu" unless contenu.is_a?(String)
    raise Invalide, "fichier trop gros pour une calibration (64 Ko au plus)" if contenu.bytesize > FICHIER_MAX

    donnees = JSON.parse(contenu, max_nesting: 10)
    raise Invalide, "ce fichier n'est pas une calibration de claudel" unless donnees.is_a?(Hash) && donnees.key?("stats")

    calibration = new(donnees)
    reglages = donnees["reglages"]
    unless reglages.is_a?(Hash) && reglages_de_l_atelier?(reglages)
      raise Invalide, "cette calibration a été faite avec d'autres réglages de claudel que ceux de l'atelier : " \
                      "ses scores ne seraient pas comparables (refaites-la avec les réglages par défaut)"
    end

    calibration
  rescue JSON::ParserError, JSON::NestingError
    raise Invalide, "fichier JSON mal formé"
  end

  # Les réglages de claudel de l'atelier, accents de diction compris : avec
  # eux (Analyseur.diction?), une calibration doit avoir été faite avec
  # (claudel --diction), sans eux, sans.
  def self.reglages_de_l_atelier?(reglages)
    calibration = Claudel::Calibration.new(reglages: JSON.parse(JSON.generate(reglages), symbolize_names: true))
    return calibration.correspond?({}) unless Analyseur.diction?

    Scansion.avec_diction { calibration.correspond?({}) }
  end
  private_class_method :reglages_de_l_atelier?

  # Forme compacte renvoyée par le navigateur à chaque analyse.
  # @param donnees [Hash] { "stats" => { critère => { "moyenne", "ecart_type", "centiles"? } }, "n",
  #   "centiles_score"? }
  def self.depuis_compacte(donnees)
    raise Invalide, "calibration importée manquante" unless donnees.is_a?(Hash)

    new(donnees)
  end

  def initialize(donnees)
    @n = lire_n(donnees["n"])
    @stats = lire_stats(donnees["stats"])
    @centiles_score = lire_centiles(donnees["centiles_score"], "score", -SCORE_MAX, SCORE_MAX)
  end

  # Pour le navigateur.
  def compacte
    { stats: @stats, n: @n, centiles_score: @centiles_score }.compact
  end

  def pour_claudel
    Claudel::Calibration.new(stats: @stats, n: @n, reglages: {}, centiles_score: @centiles_score)
  end

  private

  def lire_n(valeur)
    raise Invalide, "calibration : nombre de poèmes (n) invalide" unless valeur.is_a?(Integer) && valeur.between?(1, N_MAX)

    valeur
  end

  def lire_stats(valeur)
    raise Invalide, "calibration : statistiques (stats) manquantes" unless valeur.is_a?(Hash)

    valeur = valeur.transform_keys { |k| Analyseur::ANCIENNES_CLES_CRITERES.fetch(k.to_s.to_sym, k).to_s }
    inconnus = valeur.keys.map(&:to_s) - CRITERES.map(&:to_s)
    raise Invalide, "calibration : critère inconnu « #{inconnus.first.to_s.truncate(30)} »" if inconnus.any?

    CRITERES.to_h do |critere|
      stat = valeur[critere.to_s] || valeur[critere]
      raise Invalide, "calibration : critère « #{critere} » manquant" unless stat.is_a?(Hash)

      ajustement = lire_ajustement(stat["ajustement_longueur"] || stat[:ajustement_longueur], critere)
      # densité ajustée à la longueur des vers : elle peut passer sous 0
      cents = lire_centiles(stat["centiles"] || stat[:centiles], critere, ajustement ? -MOYENNE_MAX : 0.0, MOYENNE_MAX)
      [ critere, { moyenne: nombre(stat, "moyenne", critere, 0.0, MOYENNE_MAX),
                   ecart_type: nombre(stat, "ecart_type", critere, ECART_TYPE_MIN, ECART_TYPE_MAX),
                   centiles: cents, ajustement_longueur: ajustement }.compact ]
    end
  end

  # Ajustement du rythme à la longueur des vers (claudel 0.11, facultatif) :
  # { pente, log_moyen }, log_moyen étant le logarithme d'une longueur de
  # vers en syllabes.
  def lire_ajustement(valeur, critere)
    return nil if valeur.nil?
    raise Invalide, "calibration : ajustement_longueur de « #{critere} » invalide" unless valeur.is_a?(Hash)

    { pente: nombre(valeur, "pente", "#{critere}.ajustement_longueur", -MOYENNE_MAX, MOYENNE_MAX),
      log_moyen: nombre(valeur, "log_moyen", "#{critere}.ajustement_longueur", 0.0, LOG_LONGUEUR_MAX) }
  end

  # Centiles : facultatifs (calibrations d'avant claudel 0.6) ; sinon 101
  # nombres croissants bornés.
  def lire_centiles(valeur, quoi, min, max)
    return nil if valeur.nil?

    ok = valeur.is_a?(Array) && valeur.size == 101 &&
         valeur.all? { |x| x.is_a?(Numeric) && x.to_f.finite? && x.to_f.between?(min, max) } &&
         valeur.each_cons(2).all? { |a, b| a <= b }
    raise Invalide, "calibration : centiles de « #{quoi} » invalides (101 nombres croissants attendus)" unless ok

    valeur.map(&:to_f)
  end

  def nombre(stat, cle, critere, min, max)
    x = stat[cle] || stat[cle.to_sym]
    unless x.is_a?(Numeric) && x.to_f.finite? && x.to_f.between?(min, max)
      raise Invalide, "calibration : #{cle} de « #{critere} » invalide (attendu entre #{min} et #{max})"
    end

    x.to_f
  end
end
