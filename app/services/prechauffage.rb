# frozen_string_literal: true

require "rack/mock_request"

# Préchauffage d'un worker Puma, après le fork (config/puma.rb) :
# 1. Analyseur#prechauffer : les poèmes d'exemple, analysés et mis en cache ;
# 2. une connexion au magasin des compteurs de débit par thread de Puma
#    (Solid Cache, SQLite) : sinon chaque connexion s'ouvre à la première
#    demande qui en a besoin ;
# 3. de vraies demandes à travers l'application (/api/analyse et /api/apport
#    de chaque exemple, en cache), puis les mêmes pour l'exemple le plus court,
#    REPETITIONS fois : YJIT ne compile une méthode qu'après un certain nombre
#    d'appels ; sans ces répétitions, quelque 200 méthodes (Active Record,
#    Solid Cache, Action Pack) passaient ce seuil ensemble pendant la première
#    demande d'un visiteur (+60 à 80 ms en local, mesuré le 2026-12-03).
# Une erreur est notée, jamais levée : un worker doit démarrer.
module Prechauffage
  # Répétitions de l'exemple le plus court (2 demandes chacune).
  REPETITIONS = 25

  module_function

  # @return [Integer] durée totale, en millisecondes
  def lancer(journal: Rails.logger)
    debut = Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond)
    Rails.application.executor.wrap { Analyseur.instance.prechauffer(journal: journal) }
    ouvrir_connexions(journal)
    envoyer_demandes(journal)
    (Process.clock_gettime(Process::CLOCK_MONOTONIC, :millisecond) - debut).tap do |ms|
      journal.info("préchauffage du worker : #{ms} ms")
    end
  end

  # Ouvre d'avance autant de connexions au magasin des compteurs que Puma a
  # de threads (rien hors production : le magasin y est en mémoire).
  def ouvrir_connexions(journal)
    return unless defined?(SolidCache::Store) && Api::BaseController::MAGASIN_DEBIT.is_a?(SolidCache::Store)

    pool = SolidCache::Record.connection_pool
    nombre = [ Integer(ENV.fetch("RAILS_MAX_THREADS", "3")), pool.size ].min
    connexions = Array.new(nombre) { pool.checkout }
    connexions.each { |c| c.select_value("SELECT 1") }
  rescue StandardError => e
    journal.warn("préchauffage : connexions : #{e.class} : #{e.message}")
  ensure
    connexions&.each { |c| pool.checkin(c) }
  end

  # Dans un thread à part, comme Puma : les étiquettes de journal des
  # demandes (request_id) restent à ce thread.
  def envoyer_demandes(journal)
    Thread.new { envoyer_demandes_ici(journal) }.join
  end

  def envoyer_demandes_ici(journal)
    exemples = Exemples.tous
    court = exemples.min_by { |ex| ex[:texte].length }
    (exemples + [ court ] * REPETITIONS).each do |ex|
      params = Exemples.parametres(ex)
      { "/api/analyse" => params, "/api/apport" => params.merge("line" => 0) }.each do |chemin, corps|
        statut, = Rails.logger.silence { Rails.application.call(demande(chemin, corps)) }
        journal.warn("préchauffage : #{chemin} « #{ex[:titre]} » : #{statut}") unless statut == 200
      end
    end
  rescue StandardError => e
    journal.warn("préchauffage : demandes : #{e.class} : #{e.message}")
  end

  # Adresse des demandes de préchauffage, une par worker (TEST-NET-1,
  # RFC 5737) : leurs compteurs de débit ne sont ceux d'aucun visiteur, ni
  # ceux de l'autre worker (limite de 120 demandes par minute et adresse).
  def adresse = "192.0.2.#{(Process.pid % 254) + 1}"

  # Hôte des demandes : un de ceux que l'application accepte (config.hosts ;
  # « .localhost » en développement), sinon elle les refuse toutes (403) et
  # rien de la chaîne des demandes n'est chauffé. Aucune liste en production.
  def hote
    (Rails.application.config.hosts.grep(String).first || "localhost").delete_prefix(".")
  end

  def demande(chemin, corps)
    Rack::MockRequest.env_for(chemin, method: "POST", input: JSON.generate(corps),
                                      "CONTENT_TYPE" => "application/json", "HTTP_ACCEPT" => "application/json",
                                      "HTTP_HOST" => hote, "HTTPS" => "on", "REMOTE_ADDR" => adresse)
  end
end
