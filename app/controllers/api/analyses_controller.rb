# frozen_string_literal: true

# Analyse du poème de l'éditeur, essais de versions d'un vers, calibrations
# de référence. Rien n'est stocké : le serveur analyse et oublie.
class Api::AnalysesController < Api::BaseController
  # L'éditeur demande une analyse à chaque pause de frappe (et un essai de
  # versions s'il y en a) : une frappe soutenue reste sous ces limites.
  rate_limit to: 120, within: 1.minute, only: %i[analyse variantes], name: "analyse-minute",
             store: MAGASIN_DEBIT, with: -> { trop_de_demandes }
  rate_limit to: 2_000, within: 1.hour, only: %i[analyse variantes], name: "analyse-heure",
             store: MAGASIN_DEBIT, with: -> { trop_de_demandes }

  # POST /api/analyse
  def analyse
    render json: Analyseur.instance.analyser(RequeteAnalyse.new(params))
  end

  # POST /api/variantes
  def variantes
    render json: Analyseur.instance.variantes(RequeteAnalyse.new(params, variantes: true))
  end

  # GET /api/calibrations
  def calibrations
    expires_in 1.hour, public: true
    render json: { calibrations: Analyseur.instance.calibrations }
  end
end
