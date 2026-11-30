# frozen_string_literal: true

# Base des endpoints JSON de l'éditeur. L'analyse coûte du CPU (espeak-ng,
# scansion, claudel) : corps bornés, débit limité, erreurs en JSON.
class Api::BaseController < ApplicationController
  CORPS_MAX = 256.kilobytes

  # Compteurs de débit : le cache de l'application en production (Solid
  # Cache, partagé entre workers), un cache en mémoire ailleurs (le cache de
  # développement et de test est souvent :null_store, qui ne compte rien).
  MAGASIN_DEBIT = Rails.env.production? ? Rails.cache : ActiveSupport::Cache::MemoryStore.new

  before_action :verifier_taille_du_corps, if: -> { request.post? }

  # Le dernier rescue_from déclaré l'emporte : TropGrande (sous-classe)
  # après Invalide.
  rescue_from RequeteAnalyse::Invalide do |e|
    render json: { error: e.message }, status: :unprocessable_content
  end
  rescue_from RequeteAnalyse::TropGrande do |e|
    render json: { error: e.message }, status: :content_too_large
  end
  rescue_from ActionDispatch::Http::Parameters::ParseError do
    render json: { error: "JSON mal formé" }, status: :bad_request
  end
  rescue_from ActionController::InvalidAuthenticityToken do
    render json: { error: "session expirée : rechargez la page" }, status: :unprocessable_content
  end

  private

  def verifier_taille_du_corps
    taille = request.content_length
    if taille.nil?
      render json: { error: "longueur du corps manquante" }, status: :length_required
    elsif taille > CORPS_MAX
      render json: { error: "demande trop grande" }, status: :content_too_large
    end
  end

  def trop_de_demandes
    render json: { error: "trop de demandes : patientez un instant" }, status: :too_many_requests
  end
end
