Rails.application.routes.draw do
  # www.atelier-poetique.org -> atelier-poetique.org (même chemin, même requête)
  constraints(host: "www.atelier-poetique.org") do
    match "(*chemin)", via: :all, format: false,
                       to: redirect(status: 301) { |_params, requete| requete.url.sub("://www.", "://") }
  end

  root "editeur#show"
  get "a-propos" => "pages#a_propos", as: :a_propos
  get "confidentialite" => "pages#confidentialite", as: :confidentialite

  # Application Android (Hotwire Native) : configuration des chemins.
  get "configurations/android_v1" => "configurations#android", defaults: { format: :json }

  namespace :api do
    post "analyse" => "analyses#analyse"
    post "apport" => "analyses#apport"
    post "variantes" => "analyses#variantes"
    get "calibrations" => "analyses#calibrations"
    post "calibrations/verifier" => "analyses#verifier_calibration"
    get "exemples" => "analyses#exemples"
  end

  # Développement : envoyer un travail corrigé au laboratoire (poems/lab), et
  # ouvrir les poèmes d'un dossier de poems/ et y ranger les exports (« Dossier… »).
  if Rails.env.local?
    post "labo/corrections" => "labo#corrections"
    get "labo/dossier" => "labo#dossier"
    get "labo/fichier" => "labo#fichier"
    post "labo/ranger" => "labo#ranger"
  end

  # Santé de l'application (load balancers, supervision).
  get "up" => "rails/health#show", as: :rails_health_check
end
