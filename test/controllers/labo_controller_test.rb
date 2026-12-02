require "test_helper"

class LaboControllerTest < ActionDispatch::IntegrationTest
  DOSSIER = Rails.configuration.x.labo_corrections

  setup do
    FileUtils.rm_rf(File.dirname(DOSSIER))
    FileUtils.mkdir_p(File.dirname(DOSSIER))
  end

  teardown { FileUtils.rm_rf(File.dirname(DOSSIER)) }

  def travail(titre: "Chanson d'été", lectures: { "Les sanglots longs" => "le-sɑ̃-ˈɡlo |-ˈlɔ̃" })
    { format: "atelier-poeme", version: 1, titre: titre, texte: "Les sanglots longs\nDes violons\n",
      lectures: lectures, versions: {}, reglages: { mode: "auto", registre: "soutenu" } }
  end

  test "dépose le travail dans le laboratoire, un fichier par poème" do
    post labo_corrections_path, params: travail, as: :json
    assert_response :success
    chemin = File.join(DOSSIER, "chanson-d-ete.json")
    assert File.exist?(chemin)
    assert_equal 1, response.parsed_body["lectures"]
    assert_equal "le-sɑ̃-ˈɡlo |-ˈlɔ̃", JSON.parse(File.read(chemin))["lectures"]["Les sanglots longs"]

    post labo_corrections_path, params: travail(lectures: {}), as: :json
    assert_equal [ "chanson-d-ete.json" ], Dir.children(DOSSIER)
    assert_empty JSON.parse(File.read(chemin))["lectures"]
  end

  test "sans titre : nommé d'après le premier vers" do
    post labo_corrections_path, params: travail(titre: ""), as: :json
    assert File.exist?(File.join(DOSSIER, "les-sanglots-longs.json"))
  end

  test "refuse ce qui n'est pas un travail de l'atelier" do
    post labo_corrections_path, params: { format: "autre", texte: "x" }, as: :json
    assert_response :unprocessable_content
    assert_not Dir.exist?(DOSSIER)
  end

  test "refuse une demande venue d'un autre site" do
    post labo_corrections_path, params: travail, as: :json, headers: { "Sec-Fetch-Site" => "cross-site" }
    assert_response :forbidden
  end
end
