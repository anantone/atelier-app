require "test_helper"

class Api::AnalysesControllerTest < ActionDispatch::IntegrationTest
  POEME = [ "Mon enfant, ma sœur,", "Songe à la douceur", "", "D'aller là-bas vivre ensemble !" ].freeze

  test "analyse d'un poème" do
    post api_analyse_path, params: { lines: POEME, focus: 1 }, as: :json
    assert_response :success
    corps = response.parsed_body
    assert corps["calibrated"]
    assert_equal [ 0, 1, 3 ], corps["verses"].map { |v| v["line"] }
    assert_equal 1, corps.dig("focus", "line")
  end

  test "poème vide" do
    post api_analyse_path, params: { lines: [ "", "  " ] }, as: :json
    assert_response :success
    assert response.parsed_body["empty"]
  end

  test "versions d'un vers" do
    post api_variantes_path, params: { lines: POEME, line: 1, candidates: [ "Songe à la douceur", "Pense à la douceur" ] },
                             as: :json
    assert_response :success
    assert_equal 2, response.parsed_body.size
  end

  test "calibrations de référence" do
    get api_calibrations_path
    assert_response :success
    assert_equal %w[reference moderne classique], response.parsed_body["calibrations"].map { |c| c["key"] }
  end

  test "entrées hostiles : erreurs JSON, jamais 500" do
    post api_analyse_path, params: { lines: Array.new(201, "a") }, as: :json
    assert_response :content_too_large
    post api_analyse_path, params: { lines: [ "a" ], mode: "x" }, as: :json
    assert_response :unprocessable_content
    post api_analyse_path, params: "{\"lines\":[", headers: { "CONTENT_TYPE" => "application/json" }
    assert_response :bad_request
    post api_analyse_path, params: { lines: [ "Mon\u0000 enf\u0007ant‮, ma​ sœur 🌹 été ﷽ 你好" ] }, as: :json
    assert_response :success
  end

  test "corps trop gros refusé avant lecture" do
    post api_analyse_path, params: { lines: [ "a" * 300_000 ] }, as: :json
    assert_response :content_too_large
  end
end
