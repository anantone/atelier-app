# Journaux : l'adresse IP complète d'un visiteur n'y apparaît pas. La ligne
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
