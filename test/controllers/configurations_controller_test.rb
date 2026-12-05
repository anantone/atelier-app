# frozen_string_literal: true

require "test_helper"

class ConfigurationsControllerTest < ActionDispatch::IntegrationTest
  test "configuration Android : du JSON, l'éditeur sans tirer pour recharger" do
    get "/configurations/android_v1.json"
    assert_response :success
    assert_equal "application/json", response.media_type
    regles = response.parsed_body["rules"]
    # « ^/?$ » : l'adresse de départ de l'application n'a pas de « / » final,
    # son chemin est vide
    editeur = regles.find { |r| r["patterns"] == [ "^/?$" ] }
    assert_equal false, editeur.dig("properties", "pull_to_refresh_enabled")
    assert_equal false, editeur.dig("properties", "barre_native")
  end
end
