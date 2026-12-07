require "test_helper"

class Api::AnalysesControllerTest < ActionDispatch::IntegrationTest
  POEME = [ "Mon enfant, ma sœur,", "Songe à la douceur", "", "D'aller là-bas vivre ensemble !" ].freeze

  test "analyse d'un poème" do
    post api_analyse_path, params: { lines: POEME }, as: :json
    assert_response :success
    corps = response.parsed_body
    assert corps["calibrated"]
    assert_equal [ 0, 1, 3 ], corps["verses"].map { |v| v["line"] }
    assert_not corps.key?("focus")
    assert_includes %w[hit miss], response.headers["X-Atelier-Cache"]
  end

  test "apport d'un vers" do
    post api_apport_path, params: { lines: POEME, line: 1 }, as: :json
    assert_response :success
    assert_equal 1, response.parsed_body["line"]
    assert response.parsed_body["delta"].is_a?(Float)
    post api_apport_path, params: { lines: POEME, line: 2 }, as: :json # ligne vide
    assert_response :success
    assert_nil response.parsed_body
    post api_apport_path, params: { lines: POEME }, as: :json
    assert_response :unprocessable_content
    post api_apport_path, params: { lines: POEME, line: 9 }, as: :json
    assert_response :unprocessable_content
  end

  test "poème vide" do
    post api_analyse_path, params: { lines: [ "", "  " ] }, as: :json
    assert_response :success
    assert response.parsed_body["empty"]
  end

  test "poème hors de portée : mots soudés, refusé avec la raison" do
    post api_analyse_path, params: { lines: [ "Dormirdanstonlitlongtemps jenrêvedepuisdesnuitsentières",
                                                "Depuisquelquetempsjenrêve depuislanuitdestempsanciens" ] }, as: :json
    assert_response :unprocessable_content
    assert_match "mots soudés", response.parsed_body["error"]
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
    assert_response :unprocessable_content
    assert_match(/ligne 1 : le caractère invisible U\+0000/, response.parsed_body["error"])
  end

  test "corps trop gros refusé avant lecture" do
    post api_analyse_path, params: { lines: [ "a" * 300_000 ] }, as: :json
    assert_response :content_too_large
  end

  test "budget de temps épuisé : 429, sans analyser" do
    BudgetAnalyse.new(Api::BaseController::MAGASIN_DEBIT, OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "127.0.0.1")[0, 32]).ajouter(BudgetAnalyse::FENETRES[:heure].last)
    post api_analyse_path, params: { lines: POEME }, as: :json
    assert_response :too_many_requests
  ensure
    Api::BaseController::MAGASIN_DEBIT.clear
  end

  test "analyse trop longue : 503" do
    ordinaire = Analyseur.instance
    Analyseur.instance_variable_set(:@instance, Analyseur.new(duree_max: 0.2))
    post api_analyse_path, params: { lines: Array.new(40) { ([ "a" * 12 ] * 20).join(" ") } }, as: :json # mots de 12 lettres : pas soudés
    assert_response :service_unavailable
  ensure
    Analyseur.instance_variable_set(:@instance, ordinaire)
  end

  test "vérification d'une calibration importée" do
    reference = File.read(File.join(Gem.loaded_specs.fetch("claudel").full_gem_path, "data", "calibration.json"))
    post api_calibrations_verifier_path, params: { contenu: reference }, as: :json
    assert_response :success
    assert_equal JSON.parse(reference)["n"], response.parsed_body["n"] # le n du fichier livré, quel qu'il soit
    post api_calibrations_verifier_path, params: { contenu: "{}" }, as: :json
    assert_response :unprocessable_content
  end

  test "aucun cookie, même après une analyse" do
    get root_path
    assert_nil response.headers["Set-Cookie"]
    post api_analyse_path, params: { lines: POEME }, as: :json
    assert_response :success
    assert_nil response.headers["Set-Cookie"]
  end

  test "demandes venues d'un autre site refusées" do
    post api_analyse_path, params: { lines: POEME }, as: :json, headers: { "Sec-Fetch-Site" => "cross-site" }
    assert_response :forbidden
    post api_analyse_path, params: { lines: POEME }, as: :json, headers: { "Origin" => "https://ailleurs.example" }
    assert_response :forbidden
    post api_analyse_path, params: { lines: POEME }, as: :json,
                           headers: { "Sec-Fetch-Site" => "same-origin", "Origin" => "http://www.example.com" }
    assert_response :success
  end

  test "corps non JSON refusé" do
    post api_analyse_path, params: { lines: POEME }
    assert_response :unsupported_media_type
  end
end
