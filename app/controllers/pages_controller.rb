# frozen_string_literal: true

# Pages fixes : À propos, Confidentialité.
class PagesController < ApplicationController
  def a_propos
  end

  def confidentialite
    @mentions = Rails.application.config_for(:atelier)
  end
end
