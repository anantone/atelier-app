class ApplicationController < ActionController::Base
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Sans session ni cookie (config/initializers/session_store.rb), le jeton
  # CSRF de Rails n'a ni où vivre ni rien à protéger : aucune demande ne porte
  # d'identité. Reste à empêcher un autre site de faire envoyer des analyses
  # par le navigateur de ses visiteurs : une demande qui modifie ou coûte
  # (tout sauf GET/HEAD) doit venir de l'atelier lui-même.
  skip_forgery_protection
  before_action :verifier_origine, unless: -> { request.get? || request.head? }

  private

  # Sec-Fetch-Site (navigateurs récents) doit valoir « same-origin » ; à
  # défaut, Origin doit être celle de l'atelier. Sans l'un ni l'autre, ce
  # n'est pas un navigateur pris à partie (curl, script) : laissé passer, le
  # débit reste borné par IP.
  def verifier_origine
    site = request.headers["Sec-Fetch-Site"]
    origine = request.headers["Origin"]
    etrangere = site ? site != "same-origin" : (origine.present? && origine != request.base_url)
    render json: { error: "demande venue d'un autre site : refusée" }, status: :forbidden if etrangere
  end
end
