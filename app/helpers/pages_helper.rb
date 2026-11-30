# frozen_string_literal: true

module PagesHelper
  # Valeur de config/atelier.yml, ou une marque visible si elle manque.
  def mention(valeur)
    valeur.present? ? valeur : tag.mark("à compléter")
  end
end
