Rails.application.routes.draw do
  root "editeur#show"
  get "a-propos" => "pages#a_propos", as: :a_propos
  get "confidentialite" => "pages#confidentialite", as: :confidentialite

  namespace :api do
    post "analyse" => "analyses#analyse"
    post "variantes" => "analyses#variantes"
    get "calibrations" => "analyses#calibrations"
    post "calibrations/verifier" => "analyses#verifier_calibration"
    get "exemples" => "analyses#exemples"
  end

  # Santé de l'application (load balancers, supervision).
  get "up" => "rails/health#show", as: :rails_health_check
end
