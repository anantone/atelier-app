# frozen_string_literal: true

# Analyse du poème de l'éditeur, essais de versions d'un vers, calibrations
# de référence. Rien n'est enregistré : seules les dernières
# analyses restent un temps en mémoire vive (Analyseur, cache).
class Api::AnalysesController < Api::BaseController
  # L'éditeur demande une analyse à chaque pause de frappe (et un essai de
  # versions s'il y en a) : une frappe soutenue reste sous ces limites.
  rate_limit to: 120, within: 1.minute, only: %i[analyse apport variantes], name: "analyse-minute",
             by: -> { demandeur }, store: MAGASIN_DEBIT, with: -> { trop_de_demandes }
  rate_limit to: 2_000, within: 1.hour, only: %i[analyse apport variantes], name: "analyse-heure",
             by: -> { demandeur }, store: MAGASIN_DEBIT, with: -> { trop_de_demandes }
  # … et le temps d'analyse consommé (BudgetAnalyse), qui compte vraiment.
  around_action :compter_le_temps, only: %i[analyse apport variantes]
  rate_limit to: 30, within: 1.minute, only: :verifier_calibration, name: "verifier-calibration",
             by: -> { demandeur }, store: MAGASIN_DEBIT, with: -> { trop_de_demandes }

  # POST /api/analyse
  # En-tête X-Atelier-Cache : hit si la réponse venait du cache de l'analyseur.
  def analyse
    reponse = Analyseur.instance.analyser(RequeteAnalyse.new(params))
    response.set_header("X-Atelier-Cache", Analyseur.prendre_cache)
    render json: reponse
  end

  # POST /api/apport { …comme /api/analyse, line: indice }
  # Apport du vers : score du poème − score du poème sans lui (null pour une
  # ligne vide ou un poème d'un vers). L'éditeur le demande après l'analyse.
  def apport
    reponse = Analyseur.instance.apport(RequeteAnalyse.new(params, apport: true))
    response.set_header("X-Atelier-Cache", Analyseur.prendre_cache)
    render json: reponse
  end

  # POST /api/variantes
  def variantes
    render json: Analyseur.instance.variantes(RequeteAnalyse.new(params, variantes: true))
  end

  # POST /api/calibrations/verifier { contenu: texte du fichier JSON }
  # Vérifie une calibration faite avec `claudel --calibrer` et renvoie sa
  # forme compacte, que le navigateur garde et renvoie avec chaque analyse.
  def verifier_calibration
    render json: CalibrationImportee.depuis_fichier(params[:contenu]).compacte
  end

  # GET /api/exemples
  # Pas de cache long : le navigateur redemande, le serveur répond 304 tant
  # que la liste n'a pas changé (ETag).
  def exemples
    exemples = Exemples.tous
    render json: { exemples: exemples } if stale?(etag: exemples, public: true)
  end

  # GET /api/calibrations
  def calibrations
    expires_in 1.hour, public: true
    render json: { calibrations: Analyseur.instance.calibrations }
  end

  private

  def compter_le_temps
    budget = BudgetAnalyse.new(MAGASIN_DEBIT, demandeur)
    if budget.epuise?
      render json: { error: "trop d'analyses en peu de temps : patientez une minute" }, status: :too_many_requests
      return
    end

    Analyseur.prendre_duree_ms # rien d'une demande précédente sur ce thread
    begin
      yield
    ensure
      # seulement le temps passé à analyser, pas l'attente du verrou derrière
      # d'autres demandeurs
      budget.ajouter(Analyseur.prendre_duree_ms)
    end
  end
end
