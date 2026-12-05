# frozen_string_literal: true

# Configuration des chemins de l'application Android (Hotwire Native) : quel
# écran pour quelle adresse. L'application en garde une copie (ses assets) et
# lit celle-ci à chaque lancement. Le fichier : config/hotwire/android_v1.json.
# - .* : écran web ordinaire ;
# - / (l'éditeur) : sans « tirer pour recharger » (on y fait défiler le poème),
#   et y revenir vide la pile au lieu d'empiler un second éditeur.
# Les pages fixes n'y sont pas : l'application les ouvre dans un écran à part
# (PageActivity), pour ne pas faire quitter l'éditeur à sa WebView.
class ConfigurationsController < ApplicationController
  FICHIER_ANDROID = Rails.root.join("config/hotwire/android_v1.json")

  def android
    expires_in 5.minutes, public: true
    render json: FICHIER_ANDROID.read
  end
end
