# frozen_string_literal: true

# Poèmes d'exemple du menu « Exemples » (config/exemples.yml). Relus quand le
# fichier change (sa date de modification), sans redémarrer le serveur.
module Exemples
  FICHIER = Rails.root.join("config/exemples.yml")
  MODES = %w[auto classique contemporain].freeze
  @verrou = Mutex.new

  # @return [Array<Hash>] { id, titre, auteur, source, mode, calibration, texte }
  def self.tous
    date = File.mtime(FICHIER)
    @verrou.synchronize do
      @tous = nil unless @date == date
      @date = date
      @tous ||= lire
    end
  end

  # Paramètres de l'analyse que l'éditeur demande en ouvrant l'exemple
  # (editeur.js, ouvrirExemple et requestBody) avec les réglages par défaut :
  # mêmes paramètres, même clé de cache (Analyseur#prechauffer).
  # @param exemple [Hash] un élément de .tous
  # @return [Hash]
  def self.parametres(exemple)
    { "lines" => exemple[:texte].unicode_normalize(:nfc).split("\n", -1), "mode" => exemple[:mode] || "auto",
      "registre" => "soutenu", "calibration" => exemple[:calibration] || "reference", "transcriptions" => {} }
  end

  def self.lire
    YAML.safe_load_file(FICHIER).each_with_index.map do |e, i|
      { id: i, titre: e.fetch("titre").to_s, auteur: e["auteur"].to_s, source: e["source"].to_s,
        mode: MODES.include?(e["mode"]) ? e["mode"] : nil,
        calibration: Analyseur::FICHIERS_CALIBRATION.key?(e["calibration"]) ? e["calibration"] : nil,
        texte: e.fetch("texte").to_s.chomp }.freeze
    end.freeze
  end
  private_class_method :lire
end
