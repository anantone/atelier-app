# frozen_string_literal: true

require "open3"

# Développement seulement. « Dossier… » liste et ouvre les poèmes d'un dossier
# de poems/ (dossier, fichier) ; « Ranger » y range les exports (ranger).
# « Exporter → Envoyer au labo » dépose le travail exporté (poème, lectures
# corrigées, réglages) dans le laboratoire
# (poems/lab/corrections/), où lab/corrections_atelier.rb en tire des lots
# corrigés pour améliorer scansion. La route n'existe qu'en développement et
# en test (config/routes.rb) ; ce contrôleur refuse de toute façon ailleurs.
class LaboController < ApplicationController
  CORPS_MAX = 256.kilobytes
  FORMAT = "atelier-poeme" # app/javascript/travail.js
  EXTENSIONS = /\.(txt|json)\z/i # poèmes et travaux (« Dossier… »)

  before_action { head :not_found unless Rails.env.local? }
  # des fichiers locaux : même en lecture (GET), seulement pour l'atelier
  # lui-même (ApplicationController ne vérifie que les autres demandes ; le
  # même nom de rappel remplacerait le sien, d'où le bloc)
  before_action(only: %i[dossier fichier]) { verifier_origine }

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

  # GET /labo/dossier?chemin=lab/recueils/tome-4/originaux
  # Les poèmes (.txt) et travaux (.json) d'un dossier de poems/, pour les
  # ouvrir un à un depuis l'éditeur (menu « Dossier… »). Chemin relatif à
  # poems/, qu'il ne quitte jamais. revu : une copie du même nom existe dans
  # le dossier voisin revus/ (lab/recueils/tome-4/README.md).
  def dossier
    chemin = chemin_dans_poems(params[:chemin])
    return render(json: { error: "dossier introuvable dans poems/ : #{params[:chemin]}" }, status: :not_found) unless chemin && File.directory?(chemin)

    revus = File.join(File.dirname(chemin), "revus")
    fichiers = Dir.children(chemin).select { |n| n.match?(EXTENSIONS) && File.file?(File.join(chemin, n)) }.sort
    render json: { chemin: relatif(chemin),
                   fichiers: fichiers.map { |n| { nom: n, revu: File.exist?(File.join(revus, n)) } } }
  end

  # GET /labo/fichier?chemin=lab/recueils/tome-4/originaux/2024-01-11-bilan.txt
  # Le contenu d'un poème ou d'un travail de poems/, en texte.
  def fichier
    chemin = chemin_dans_poems(params[:chemin])
    unless chemin && File.file?(chemin) && File.basename(chemin).match?(EXTENSIONS)
      return render(json: { error: "fichier introuvable dans poems/ : #{params[:chemin]}" }, status: :not_found)
    end
    return render(json: { error: "fichier trop gros pour un poème" }, status: :content_too_large) if File.size(chemin) > CORPS_MAX

    send_data File.binread(chemin), type: "text/plain; charset=utf-8", disposition: :inline
  end

  # POST /labo/ranger { "dossier": "lab/recueils/tome-4/originaux", "essai": true }
  # Lance lab/recueils/ranger_exports.rb sur le recueil du dossier (celui qui
  # contient originaux/) : les exports du dossier de téléchargements vont dans
  # travail/ et revus/, suivi.md est mis à jour. essai : --essai, rien ne
  # bouge. Renvoie la sortie du script.
  def ranger
    corps = JSON.parse(request.raw_post.presence || "{}")
    dossier = chemin_dans_poems(corps["dossier"])
    recueil = dossier && (File.basename(dossier) == "originaux" ? File.dirname(dossier) : dossier)
    unless recueil && File.directory?(File.join(recueil, "originaux"))
      return render(json: { error: "pas un recueil (sans originaux/) : #{corps['dossier']}" }, status: :unprocessable_content)
    end
    return render(json: { error: "script introuvable : #{SCRIPT_RANGER}" }, status: :unprocessable_content) unless File.exist?(SCRIPT_RANGER)

    args = [ RbConfig.ruby, SCRIPT_RANGER, recueil ]
    reglage = Rails.configuration.x.labo_telechargements
    args << reglage if reglage.is_a?(String)
    args << "--essai" if corps["essai"]
    sortie, statut = Open3.capture2e(*args)
    return render json: { sortie: sortie, essai: !!corps["essai"] } if statut.success?

    render json: { error: sortie.strip.lines.last.to_s.strip.presence || "le script a échoué", sortie: sortie },
           status: :unprocessable_content
  rescue JSON::ParserError
    render json: { error: "JSON mal formé" }, status: :bad_request
  end

  private

  SCRIPT_RANGER = Rails.root.join("../lab/recueils/ranger_exports.rb").expand_path.to_s

  # poems/ (le dossier au-dessus de l'application) ; les tests en donnent un autre
  def racine
    reglage = Rails.configuration.x.labo_racine
    File.expand_path(reglage.is_a?(String) ? reglage : Rails.root.join("..").to_s)
  end

  # Chemin absolu de +relatif+ dans poems/, ou nil s'il en sort.
  def chemin_dans_poems(relatif)
    return nil if relatif.blank?

    chemin = File.expand_path(relatif.to_s.delete_prefix("/"), racine)
    chemin == racine || chemin.start_with?("#{racine}/") ? chemin : nil
  end

  def relatif(chemin) = chemin == racine ? "." : chemin.delete_prefix("#{racine}/")

  # Le titre, ou à défaut le premier vers, en minuscules ASCII.
  def nom_de_fichier(travail)
    titre = travail["titre"].to_s.strip
    titre = travail["texte"].lines.map(&:strip).find(&:present?).to_s if titre.empty?
    nom = I18n.transliterate(titre).downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, "")[0, 60]
    nom.presence || "poeme"
  end
end
