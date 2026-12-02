# frozen_string_literal: true

# Développement seulement : « Exporter → Envoyer au labo » dépose le travail
# exporté (poème, lectures corrigées, réglages) dans le laboratoire
# (poems/lab/corrections/), où lab/corrections_atelier.rb en tire des lots
# corrigés pour améliorer scansion. La route n'existe qu'en développement et
# en test (config/routes.rb) ; ce contrôleur refuse de toute façon ailleurs.
class LaboController < ApplicationController
  CORPS_MAX = 256.kilobytes
  FORMAT = "atelier-poeme" # app/javascript/travail.js

  before_action { head :not_found unless Rails.env.local? }

  # POST /labo/corrections (corps : le travail exporté, en JSON)
  def corrections
    return render(json: { error: "travail trop gros" }, status: :content_too_large) if request.raw_post.bytesize > CORPS_MAX

    travail = JSON.parse(request.raw_post)
    unless travail.is_a?(Hash) && travail["format"] == FORMAT && travail["texte"].is_a?(String)
      return render json: { error: "ce n'est pas un travail de l'atelier" }, status: :unprocessable_content
    end

    # le laboratoire est à côté de l'application ; les tests en donnent un
    # autre (config.x non réglé : un OrderedOptions vide, pas nil)
    reglage = Rails.configuration.x.labo_corrections
    dossier = reglage.is_a?(String) ? reglage : Rails.root.join("../lab/corrections").expand_path.to_s
    unless Dir.exist?(File.dirname(dossier))
      return render json: { error: "laboratoire introuvable : #{File.dirname(dossier)}" }, status: :unprocessable_content
    end

    FileUtils.mkdir_p(dossier)
    # un fichier par poème : le renvoyer remplace la version précédente
    chemin = File.join(dossier, "#{nom_de_fichier(travail)}.json")
    File.write(chemin, JSON.pretty_generate(travail) + "\n")
    render json: { fichier: chemin.delete_prefix("#{File.dirname(dossier, 2)}/"),
                   lectures: travail["lectures"].is_a?(Hash) ? travail["lectures"].size : 0 }
  rescue JSON::ParserError
    render json: { error: "JSON mal formé" }, status: :bad_request
  end

  private

  # Le titre, ou à défaut le premier vers, en minuscules ASCII.
  def nom_de_fichier(travail)
    titre = travail["titre"].to_s.strip
    titre = travail["texte"].lines.map(&:strip).find(&:present?).to_s if titre.empty?
    nom = I18n.transliterate(titre).downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, "")[0, 60]
    nom.presence || "poeme"
  end
end
