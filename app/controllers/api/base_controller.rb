# frozen_string_literal: true

# Base des endpoints JSON de l'éditeur. L'analyse coûte du CPU (espeak-ng,
# scansion, claudel) : corps bornés, débit limité, erreurs en JSON.
class Api::BaseController < ApplicationController
  CORPS_MAX = 256.kilobytes

  # Compteurs de débit : le cache de l'application en production (Solid
  # Cache, partagé entre workers), un cache en mémoire ailleurs (le cache de
  # développement et de test est souvent :null_store, qui ne compte rien).
  MAGASIN_DEBIT = Rails.env.production? ? Rails.cache : ActiveSupport::Cache::MemoryStore.new

  before_action :verifier_taille_du_corps, :verifier_json, if: -> { request.post? }

  # Erreur imprévue : son message peut citer le poème (phonemizer_ffi cite le
  # texte qu'il n'a pas su lire), et Rails le journaliserait. Le journal en
  # garde la classe et la pile, sans message. Déclaré en premier : les
  # rescue_from plus précis, déclarés après, l'emportent.
  rescue_from StandardError do |e|
    raise e if Rails.env.development? # la page d'erreur de Rails, sur sa propre machine

    pile = Rails.backtrace_cleaner.clean(e.backtrace || []).first(15)
    logger.error([ "Erreur imprévue : #{e.class}", *pile ].join("\n  "))
    render json: { error: "erreur du serveur : l'analyse a échoué" }, status: :internal_server_error
  end
  # Le dernier rescue_from déclaré l'emporte : TropGrande (sous-classe)
  # après Invalide.
  rescue_from RequeteAnalyse::Invalide do |e|
    render json: { error: e.message }, status: :unprocessable_content
  end
  rescue_from RequeteAnalyse::TropGrande do |e|
    render json: { error: e.message }, status: :content_too_large
  end
  rescue_from Analyseur::TropLongue do
    render json: { error: "analyse trop longue : raccourcissez le poème ou ses répétitions" }, status: :service_unavailable
  end
  # Poème que claudel ne sait pas lire (mots soudés…) : il dit pourquoi.
  rescue_from Claudel::HorsDePortee do |e|
    render json: { error: e.message }, status: :unprocessable_content
  end
  rescue_from ActionDispatch::Http::Parameters::ParseError do
    render json: { error: "JSON mal formé" }, status: :bad_request
  end
  private

  # Demandeur pour les compteurs de débit : l'IP, pseudonymisée (HMAC avec
  # le secret de l'application) pour que les clés du cache ne la montrent
  # pas en clair.
  def demandeur
    @demandeur ||= OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, request.remote_ip.to_s)[0, 32]
  end

  # Un formulaire d'un autre site ne peut pas envoyer de JSON sans
  # autorisation CORS : exiger ce type ferme encore la porte.
  def verifier_json
    return if request.media_type == "application/json"

    render json: { error: "corps JSON attendu" }, status: :unsupported_media_type
  end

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
