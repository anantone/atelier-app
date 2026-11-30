# frozen_string_literal: true

# Paramètres d'une analyse (ou d'un essai de versions), vérifiés et nettoyés
# avant d'atteindre espeak-ng : tailles bornées (l'analyse coûte du CPU),
# valeurs sur liste blanche, caractères de contrôle et de format remplacés.
#
# Les caractères retirés sont remplacés par une espace, jamais supprimés : les
# positions de caractères renvoyées par l'analyse doivent rester celles du
# texte de l'éditeur.
class RequeteAnalyse
  # Demande mal formée (422).
  class Invalide < StandardError; end
  # Demande trop grande (413).
  class TropGrande < Invalide; end

  VERS_MAX = 200            # borne haute du corpus classique (Malherbə)
  CARACTERES_PAR_VERS = 300
  CARACTERES_MAX = 12_000
  CANDIDATS_MAX = 20
  # Un essai de versions réanalyse le poème entier pour chaque candidat, sous
  # le verrou d'espeak : candidats × caractères du poème est borné (mesuré le
  # 2026-11-30 : 200 vers de 100 caractères ≈ 2,4 s par analyse ; 20 versions
  # sur ce poème, 36 s sans budget).
  BUDGET_VARIANTES = 60_000
  LECTURE_MAX = 600         # caractères d'une lecture corrigée
  POIDS_MAX = 3.0

  MODES = %w[auto classique contemporain].freeze
  REGISTRES = %w[soutenu parle].freeze

  # Contrôle (sauf tabulation, traitée à part), format (zéro-largeur,
  # marques de direction…), substituts isolés, usage privé, non attribués.
  INDESIRABLES = /[\p{Cc}\p{Cf}\p{Cs}\p{Co}\p{Cn}]/

  attr_reader :lignes, :mode, :registre, :calibration, :poids, :transcriptions,
              :focus, :ligne, :candidats

  # @param params [ActionController::Parameters, Hash] corps JSON de la demande
  # @param variantes [Boolean] vrai pour /api/variantes (ligne + candidats exigés)
  def initialize(params, variantes: false)
    params = params.to_unsafe_h if params.respond_to?(:to_unsafe_h)
    @lignes = lire_lignes(params["lines"])
    @mode = choix(params["mode"], MODES, "auto")
    @registre = choix(params["registre"], REGISTRES, "soutenu")
    @calibration = choix(params["calibration"], Analyseur::CALIBRATIONS, "reference")
    @poids = lire_poids(params["weights"])
    @transcriptions = lire_transcriptions(params["transcriptions"])
    @focus = indice(params["focus"])
    return unless variantes

    @ligne = indice(params["line"]) or raise Invalide, "ligne manquante"
    raise Invalide, "ligne hors du poème" if @ligne >= @lignes.size

    @candidats = lire_candidats(params["candidates"])
    return if @candidats.size * [ @lignes.sum(&:length), 1 ].max <= BUDGET_VARIANTES

    raise TropGrande, "trop de versions pour un poème de cette longueur : " \
                      "#{[ BUDGET_VARIANTES / [ @lignes.sum(&:length), 1 ].max, 1 ].max} au plus"
  end

  private

  def lire_lignes(valeur)
    raise Invalide, "lignes manquantes" unless valeur.is_a?(Array)
    raise TropGrande, "poème trop long : #{VERS_MAX} lignes au plus" if valeur.size > VERS_MAX

    lignes = valeur.map { |l| texte(l, CARACTERES_PAR_VERS, "vers trop long : #{CARACTERES_PAR_VERS} caractères au plus") }
    if lignes.sum(&:length) > CARACTERES_MAX
      raise TropGrande, "poème trop long : #{CARACTERES_MAX} caractères au plus"
    end

    lignes
  end

  def lire_candidats(valeur)
    raise Invalide, "versions manquantes" unless valeur.is_a?(Array)
    raise TropGrande, "trop de versions : #{CANDIDATS_MAX} au plus" if valeur.size > CANDIDATS_MAX

    valeur.map { |c| texte(c, CARACTERES_PAR_VERS, "version trop longue : #{CARACTERES_PAR_VERS} caractères au plus") }
  end

  # { texte du vers => lecture } ; les clés sont nettoyées comme les vers pour
  # retrouver leur vers. Seules les lectures non vides sont gardées.
  def lire_transcriptions(valeur)
    return {} if valeur.nil?
    raise Invalide, "lectures corrigées mal formées" unless valeur.is_a?(Hash)
    raise TropGrande, "trop de lectures corrigées" if valeur.size > VERS_MAX

    valeur.each_with_object({}) do |(vers, lue), h|
      next unless lue.is_a?(String)

      lue = texte(lue, LECTURE_MAX, "lecture corrigée trop longue").strip
      h[texte(vers, CARACTERES_PAR_VERS, "vers trop long").strip] = lue unless lue.empty?
    end
  end

  def lire_poids(valeur)
    return {} if valeur.nil?
    raise Invalide, "poids mal formés" unless valeur.is_a?(Hash)

    valeur.each_with_object({}) do |(cle, v), h|
      cle = cle.to_s.to_sym
      next unless Analyseur::ETIQUETTES_CRITERES.key?(cle)

      nombre = Float(v, exception: false)
      raise Invalide, "poids invalide : #{cle}" unless nombre&.finite?

      h[cle] = nombre.clamp(0.0, POIDS_MAX)
    end
  end

  def choix(valeur, permis, defaut)
    return defaut if valeur.nil?

    valeur = valeur.to_s
    raise Invalide, "valeur inconnue : #{valeur.truncate(40)}" unless permis.include?(valeur)

    valeur
  end

  def indice(valeur)
    return nil if valeur.nil?

    n = Integer(valeur, exception: false)
    raise Invalide, "indice invalide" unless n && n >= 0 && n < VERS_MAX

    n
  end

  # Chaîne UTF-8 valide, bornée, sans caractère indésirable (chacun devient
  # une espace, pour garder les positions).
  def texte(valeur, max, message)
    raise Invalide, "texte attendu" unless valeur.is_a?(String)

    s = valeur.dup.force_encoding(Encoding::UTF_8)
    s = s.scrub(" ") unless s.valid_encoding?
    raise TropGrande, message if s.length > max

    s.tr("\t", " ").gsub(INDESIRABLES, " ")
  end
end
