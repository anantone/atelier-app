# frozen_string_literal: true

# Poèmes d'exemple du menu « Exemples » (config/exemples.yml), lus une fois.
module Exemples
  FICHIER = Rails.root.join("config/exemples.yml")
  MODES = %w[auto classique contemporain].freeze

  # @return [Array<Hash>] { id, titre, auteur, source, mode, texte }
  def self.tous
    @tous ||= YAML.safe_load_file(FICHIER).each_with_index.map do |e, i|
      { id: i, titre: e.fetch("titre").to_s, auteur: e["auteur"].to_s, source: e["source"].to_s,
        mode: MODES.include?(e["mode"]) ? e["mode"] : nil, texte: e.fetch("texte").to_s.chomp }.freeze
    end.freeze
  end
end
