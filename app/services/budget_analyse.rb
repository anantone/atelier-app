# frozen_string_literal: true

# Temps d'analyse consommé par un demandeur (empreinte de son IP),
# en millisecondes, par fenêtres fixes d'une minute et d'une heure. Compter
# les demandes ne suffit pas : une demande peut coûter 3 ms ou 4 s, et
# pendant ce temps elle tient le verrou d'espeak de son worker.
class BudgetAnalyse
  FENETRES = {
    minute: [ 1.minute, Integer(ENV.fetch("ATELIER_BUDGET_MINUTE_MS", "30000")) ],
    heure: [ 1.hour, Integer(ENV.fetch("ATELIER_BUDGET_HEURE_MS", "600000")) ]
  }.freeze

  # @param magasin [ActiveSupport::Cache::Store] compteurs (partagés entre workers en production)
  # @param demandeur [String] empreinte de l'IP (Api::BaseController#demandeur)
  def initialize(magasin, demandeur)
    @magasin = magasin
    @demandeur = demandeur
  end

  # Vrai si une fenêtre a déjà épuisé son budget.
  def epuise?
    FENETRES.any? { |nom, (duree, max)| @magasin.read(cle(nom, duree), raw: true).to_i >= max }
  end

  # Ajoute le temps d'une analyse (même interrompue) à chaque fenêtre.
  def ajouter(millisecondes)
    ms = millisecondes.ceil
    FENETRES.each do |nom, (duree, _)|
      @magasin.increment(cle(nom, duree), ms, expires_in: duree * 2)
    end
  end

  private

  def cle(nom, duree)
    "budget-analyse:#{nom}:#{Time.now.to_i / duree.to_i}:#{@demandeur}"
  end
end
