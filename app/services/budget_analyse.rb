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

  # Vrai si une fenêtre a déjà épuisé son budget. Une seule lecture pour
  # les deux fenêtres : chaque accès au magasin de production (Solid Cache,
  # SQLite) coûte, à chaque demande.
  def epuise?
    cles = FENETRES.to_h { |nom, (duree, max)| [ cle(nom, duree), max ] }
    lus = @magasin.read_multi(*cles.keys, raw: true)
    cles.any? { |cle, max| lus[cle].to_i >= max }
  end

  # Ajoute le temps d'une analyse (même interrompue) à chaque fenêtre. Rien
  # pour 0 ms (réponse du cache de l'analyseur) : pas d'écriture inutile.
  def ajouter(millisecondes)
    ms = millisecondes.ceil
    return if ms <= 0

    FENETRES.each do |nom, (duree, _)|
      @magasin.increment(cle(nom, duree), ms, expires_in: duree * 2)
    end
  end

  private

  def cle(nom, duree)
    "budget-analyse:#{nom}:#{Time.now.to_i / duree.to_i}:#{@demandeur}"
  end
end
