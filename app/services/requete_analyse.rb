# frozen_string_literal: true

# Paramètres d'une analyse (ou d'un essai de versions), vérifiés avant
# d'atteindre espeak-ng : tailles bornées (l'analyse coûte du CPU), valeurs et
# caractères sur liste blanche.
#
# L'atelier ne lit que le français : un vers ne contient que les lettres du
# français, des chiffres, des espaces et la ponctuation courante ; tout autre
# caractère (emoji, autre alphabet, caractère de contrôle ou invisible) est
# refusé avec un message qui dit lequel et où, plutôt que nettoyé en silence.
# Tous les caractères permis tiennent dans une unité UTF-16 : les positions
# renvoyées par l'analyse sont aussi celles de l'éditeur (JavaScript).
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

  # Lettres du français (forme composée, NFC : l'éditeur normalise),
  # chiffres, espaces (dont insécables, fine comprise) et ponctuation courante.
  # Les chiffres restent dans le vers : scansion lit les nombres en lettres
  # (Scansion::Nombres) et rattache leurs sons aux chiffres ; de même le
  # signe %, lu « pour cent ».
  LETTRES = "a-zA-ZàâäæçéèêëîïôöœùûüÿÀÂÄÆÇÉÈÊËÎÏÔÖŒÙÛÜŸ"
  CHIFFRES = "0-9"
  ESPACES = " \t\u00A0\u202F\u2009"
  PONCTUATION = ".,;:!?…'’‘\"«»“”()\\[\\]/*%\\-‐‑–—"
  HORS_VERS = /[^#{LETTRES}#{CHIFFRES}#{ESPACES}#{PONCTUATION}]/o
  # Espaces en tête et en fin de vers, insécables comprises : l'éditeur les
  # ôte de même (trim de JavaScript) pour nommer le vers d'une lecture
  # corrigée. String#strip laisserait les insécables : la lecture corrigée
  # d'un vers collé avec son retrait ne le retrouverait pas.
  RETRAIT = /\A[#{ESPACES}]+/o
  MARGES = /#{RETRAIT}|[#{ESPACES}]+\z/o
  # La date d'un poème, seule sur sa dernière ligne (jour/mois/année : 24/12/26,
  # 1-2/3/2026, en italique ou non) : ce n'est pas un vers.
  DATE_DU_BAS = %r{\A[_*]?(?:\d[\d/ –-]*[ –-])?(?:0?[1-9]|[12]\d|3[01])/(?:0?[1-9]|1[0-2])/(?:\d{4}|\d{2})[_*]?\z}
  # Un mot (lettres liées par apostrophes et traits d'union) de plus de
  # MOT_MAX caractères n'existe pas en français et coûte cher à phonétiser
  # (mesuré : 300 voyelles d'affilée ≈ 1,8 s pour un seul vers).
  MOT_MAX = 40
  MOT_TROP_LONG = /[#{LETTRES}'’‘\-‐‑]{#{MOT_MAX + 1},}/o

  # Lecture corrigée : l'alphabet phonétique (API) du français tel que le
  # sort scansion, le tilde combinant des nasales, et les séparateurs que
  # scansion accepte (- | / espaces ˈ ˌ ').
  LETTRES_API = "abdefgijklmnopstuvwyzɑɛɔøœəʁʃʒɲŋɥɡʀrxhãẽĩõũ\u0303ː"
  HORS_LECTURE = /[^#{LETTRES_API}\-|\/ ˈˌ']/o

  attr_reader :lignes, :mode, :registre, :calibration, :calibration_importee, :poids,
              :transcriptions, :ligne, :candidats

  # Le vers sans les espaces qui l'entourent (MARGES).
  # @return [String]
  def self.sans_marges(vers) = vers.gsub(MARGES, "")

  # @param params [ActionController::Parameters, Hash] corps JSON de la demande
  # @param variantes [Boolean] vrai pour /api/variantes (ligne + candidats exigés)
  # @param apport [Boolean] vrai pour /api/apport (ligne exigée)
  def initialize(params, variantes: false, apport: false)
    params = params.to_unsafe_h if params.respond_to?(:to_unsafe_h)
    @lignes = lire_lignes(params["lines"])
    @mode = choix(params["mode"], MODES, "auto")
    @registre = choix(params["registre"], REGISTRES, "soutenu")
    @calibration = choix(params["calibration"], Analyseur::CALIBRATIONS, "auto")
    if @calibration == "importee"
      @calibration_importee_brute = params["calibration_importee"]
      @calibration_importee = CalibrationImportee.depuis_compacte(@calibration_importee_brute).pour_claudel
    end
    @poids = lire_poids(params["weights"])
    @transcriptions = lire_transcriptions(params["transcriptions"])
    return unless variantes || apport

    @ligne = indice(params["line"]) or raise Invalide, "ligne manquante"
    raise Invalide, "ligne hors du poème" if @ligne >= @lignes.size
    return unless variantes

    @candidats = lire_candidats(params["candidates"])
    return if @candidats.size * [ @lignes.sum(&:length), 1 ].max <= BUDGET_VARIANTES

    raise TropGrande, "trop de versions pour un poème de cette longueur : " \
                      "#{[ BUDGET_VARIANTES / [ @lignes.sum(&:length), 1 ].max, 1 ].max} au plus"
  end

  # Empreinte de tout ce dont dépend l'analyse (pas la ligne ni les
  # candidats) : clé du cache d'Analyseur.
  # @return [String]
  def cle
    @cle ||= Digest::SHA256.hexdigest(JSON.generate([ @lignes, @mode, @registre, @calibration, @calibration_importee_brute,
                                                      @poids.sort, @transcriptions.sort ]))
  end

  private

  def lire_lignes(valeur)
    raise Invalide, "lignes manquantes" unless valeur.is_a?(Array)
    raise TropGrande, "poème trop long : #{VERS_MAX} lignes au plus" if valeur.size > VERS_MAX

    lignes = sans_date_du_bas(valeur).each_with_index.map do |l, i|
      texte(l, CARACTERES_PAR_VERS, "ligne #{i + 1}", hors: HORS_VERS)
    end
    if lignes.sum(&:length) > CARACTERES_MAX
      raise TropGrande, "poème trop long : #{CARACTERES_MAX} caractères au plus"
    end

    lignes
  end

  # La date du bas devient une ligne vide, que l'analyse saute : les autres
  # lignes gardent leur numéro.
  def sans_date_du_bas(valeur)
    # ce qui n'est pas du texte lisible reste tel quel : texte le refusera
    lisible = ->(l) { l.is_a?(String) && l.encoding == Encoding::UTF_8 && l.valid_encoding? }
    i = valeur.rindex { |l| !lisible.(l) || !self.class.sans_marges(l).empty? }
    return valeur unless i && lisible.(valeur[i]) && self.class.sans_marges(valeur[i]).match?(DATE_DU_BAS)

    valeur.dup.tap { |v| v[i] = "" }
  end

  def lire_candidats(valeur)
    raise Invalide, "versions manquantes" unless valeur.is_a?(Array)
    raise TropGrande, "trop de versions : #{CANDIDATS_MAX} au plus" if valeur.size > CANDIDATS_MAX

    valeur.map { |c| texte(c, CARACTERES_PAR_VERS, "version « #{c.to_s.truncate(40)} »", hors: HORS_VERS) }
  end

  # { texte du vers => lecture }. Seules les lectures non vides sont gardées ;
  # une clé qui n'est pas un vers permis ne peut viser aucun vers : ignorée.
  def lire_transcriptions(valeur)
    return {} if valeur.nil?
    raise Invalide, "lectures corrigées mal formées" unless valeur.is_a?(Hash)
    raise TropGrande, "trop de lectures corrigées" if valeur.size > VERS_MAX

    valeur.each_with_object({}) do |(vers, lue), h|
      next unless lue.is_a?(String)

      next unless vers.is_a?(String) && vers.length <= CARACTERES_PAR_VERS && vers.valid_encoding? &&
                  !vers.match?(HORS_VERS)

      lue = texte(lue, LECTURE_MAX, "lecture de « #{vers.strip.truncate(40)} »", hors: HORS_LECTURE,
                  explication: "une lecture s'écrit en alphabet phonétique (API), syllabes séparées par « - »").strip
      h[self.class.sans_marges(vers.tr("\t", " "))] = lue unless lue.empty?
    end
  end

  def lire_poids(valeur)
    return {} if valeur.nil?
    raise Invalide, "poids mal formés" unless valeur.is_a?(Hash)

    valeur.each_with_object({}) do |(cle, v), h|
      cle = cle.to_s.to_sym
      cle = Analyseur::ANCIENNES_CLES_CRITERES.fetch(cle, cle)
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

  EXPLICATION_VERS = "l'atelier ne lit que le français : lettres, chiffres, espaces et ponctuation courante"

  # Chaîne UTF-8 valide, bornée, sans caractère hors de la liste +hors+ ; les
  # tabulations deviennent des espaces (même longueur).
  # @param ou [String] où est le texte, pour le message (« ligne 3 »)
  def texte(valeur, max, ou, hors:, explication: EXPLICATION_VERS)
    raise Invalide, "#{ou} : texte attendu" unless valeur.is_a?(String)

    s = valeur.dup.force_encoding(Encoding::UTF_8)
    raise Invalide, "#{ou} : encodage invalide (UTF-8 attendu)" unless s.valid_encoding?
    raise TropGrande, "#{ou} : trop long (#{max} caractères au plus)" if s.length > max

    if (c = s[hors])
      raise Invalide, "#{ou} : #{decrire(c)} n'est pas permis — #{explication}"
    end
    if hors == HORS_VERS && (mot = s[MOT_TROP_LONG])
      raise Invalide, "#{ou} : mot trop long (« #{mot.truncate(20)} », #{MOT_MAX} caractères au plus)"
    end

    s.tr("\t", " ")
  end

  # « 🌹 », ou le nom du point de code pour un caractère invisible.
  def decrire(c)
    return "le caractère « #{c} »" unless c.match?(/[\p{C}\p{Z}\p{M}]/)

    format("le caractère invisible U+%04X", c.ord)
  end
end
