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

  RACINE = Rails.configuration.x.labo_racine

  def recueil
    originaux = File.join(RACINE, "lab/recueils/tome/originaux")
    FileUtils.mkdir_p([ originaux, File.join(RACINE, "lab/recueils/tome/revus"), File.join(RACINE, "lab/recueils/tome/travail") ])
    File.write(File.join(originaux, "b-bilan.txt"), "Un vers\n")
    File.write(File.join(originaux, "a-aspirations.txt"), "On peut se demander pourquoi\n")
    File.write(File.join(originaux, "notes.md"), "pas un poème\n")
    File.write(File.join(RACINE, "lab/recueils/tome/revus/a-aspirations.txt"), "revu\n")
    File.write(File.join(RACINE, "../dehors.txt"), "hors de poems\n")
  end

  test "Dossier… : liste les poèmes et travaux d'un dossier de poems/, revus marqués" do
    recueil
    get labo_dossier_path, params: { chemin: "lab/recueils/tome/originaux/" }
    assert_response :success
    j = response.parsed_body
    assert_equal "lab/recueils/tome/originaux", j["chemin"]
    assert_equal [ { "nom" => "a-aspirations.txt", "revu" => true }, { "nom" => "b-bilan.txt", "revu" => false } ], j["fichiers"]
  end

  test "Dossier… : renvoie le texte d'un poème" do
    recueil
    get labo_fichier_path, params: { chemin: "lab/recueils/tome/originaux/b-bilan.txt" }
    assert_response :success
    assert_equal "Un vers\n", response.body
  end

  test "Dossier… : ne sort pas de poems/ et ne sert que .txt et .json" do
    recueil
    [ "../dehors.txt", "lab/../../dehors.txt", "lab/recueils/../../../dehors.txt", "/../dehors.txt",
      "../../../../etc/hostname" ].each do |chemin|
      get labo_fichier_path, params: { chemin: chemin }
      assert_response :not_found, chemin
    end
    get labo_fichier_path, params: { chemin: "lab/recueils/tome/originaux/notes.md" }
    assert_response :not_found
    get labo_dossier_path, params: { chemin: ".." }
    assert_response :not_found
    get labo_dossier_path, params: { chemin: "lab/recueils/tome/originaux", "format" => "json" },
                          headers: { "Sec-Fetch-Site" => "cross-site" }
    assert_response :forbidden
  end

  TELECHARGEMENTS = Rails.configuration.x.labo_telechargements

  test "Ranger : essai sans rien déplacer, puis range dans revus/ et travail/" do
    recueil
    FileUtils.mkdir_p(TELECHARGEMENTS)
    File.write(File.join(TELECHARGEMENTS, "b-bilan-relu.txt"), "Un vers revu\n")
    File.write(File.join(TELECHARGEMENTS, "b-bilan-relu.atelier.json"), "{}\n")
    File.write(File.join(TELECHARGEMENTS, "autre.txt"), "pas de ce recueil\n")

    post labo_ranger_path, params: { dossier: "lab/recueils/tome/originaux", essai: true }, as: :json
    assert_response :success
    assert_match(/rangerait b-bilan-relu\.txt/, response.parsed_body["sortie"])
    assert File.exist?(File.join(TELECHARGEMENTS, "b-bilan-relu.txt"))

    post labo_ranger_path, params: { dossier: "lab/recueils/tome/originaux" }, as: :json
    assert_response :success
    tome = File.join(RACINE, "lab/recueils/tome")
    assert_equal "Un vers revu\n", File.read(File.join(tome, "revus/b-bilan.txt"))
    assert File.exist?(File.join(tome, "travail/b-bilan.atelier.json"))
    assert File.exist?(File.join(TELECHARGEMENTS, "autre.txt"))
  end

  test "Ranger : refuse un dossier qui n'est pas un recueil, ou hors de poems/" do
    recueil
    [ "lab/recueils", "../..", "" ].each do |dossier|
      post labo_ranger_path, params: { dossier: dossier }, as: :json
      assert_response :unprocessable_content, dossier
    end
  end

  test "refuse une demande venue d'un autre site" do
    post labo_corrections_path, params: travail, as: :json, headers: { "Sec-Fetch-Site" => "cross-site" }
    assert_response :forbidden
  end
end
