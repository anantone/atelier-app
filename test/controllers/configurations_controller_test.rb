# frozen_string_literal: true

require "test_helper"

class ConfigurationsControllerTest < ActionDispatch::IntegrationTest
  test "configuration Android : du JSON, l'éditeur sans tirer pour recharger" do
    get "/configurations/android_v1.json"
    assert_response :success
    assert_equal "application/json", response.media_type
    regles = response.parsed_body["rules"]
    editeur = regles.find { |r| r["patterns"] == [ "^/$" ] }
    assert_equal false, editeur.dig("properties", "pull_to_refresh_enabled")
  end
end
