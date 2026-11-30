Rails.application.routes.draw do
  root "editeur#show"

  namespace :api do
    post "analyse" => "analyses#analyse"
    post "variantes" => "analyses#variantes"
    get "calibrations" => "analyses#calibrations"
  end

  # Santé de l'application (load balancers, supervision).
  get "up" => "rails/health#show", as: :rails_health_check
end
