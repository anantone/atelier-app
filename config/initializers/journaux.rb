# Journaux : ni l'adresse IP complète d'un visiteur, ni son texte. La ligne
# « Started POST "/api/analyse" for … » de Rails porte l'IP tronquée
# (IPv4 : /24, IPv6 : /48), assez pour lire un incident, pas pour suivre
# quelqu'un. Le texte des poèmes est déjà masqué (filter_parameter_logging.rb).
require "ipaddr"
require "rails/rack/logger"

module IpTronquee
  def self.de(ip)
    adresse = IPAddr.new(ip.to_s)
    "#{adresse.mask(adresse.ipv4? ? 24 : 48)}/#{adresse.ipv4? ? 24 : 48}"
  rescue IPAddr::Error
    "?"
  end

  module DansLeJournal
    private

    def started_request_message(request)
      format('Started %s "%s" for %s at %s', request.raw_request_method, request.filtered_path,
             IpTronquee.de(request.remote_ip), Time.now)
    end
  end
end

Rails::Rack::Logger.prepend(IpTronquee::DansLeJournal)

# Erreurs traitées par rescue_from : Rails en journalise le message, qui peut
# citer le poème (« mot trop long (« … ») »). Le journal ne garde que la classe
# de l'erreur et l'endroit ; le message ne va qu'à l'auteur du poème.
module ErreurSansMessage
  def rescue_from_callback(event)
    erreur = event.payload[:exception]
    lieu = erreur.backtrace&.first&.delete_prefix("#{Rails.root}/")
    info { "rescue_from handled #{erreur.class} - #{lieu}" }
  end
end

ActiveSupport.on_load(:action_controller_base) do
  ActionController::LogSubscriber.prepend(ErreurSansMessage)
end
