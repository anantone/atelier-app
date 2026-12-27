require "test_helper"

class PagesControllerTest < ActionDispatch::IntegrationTest
  test "À propos" do
    get a_propos_path
    assert_response :success
    assert_select "h2", "À propos de l'atelier"
    assert_select "a[href='https://git.unicaen.fr/malherbe/corpus']"
    # logiciel libre (AGPL) : la page offre le code source de l'atelier lui-même
    assert_select "a[href='https://codeberg.org/anantone/atelier-app']"
  end

  test "Confidentialité : les mentions de config/atelier.yml, « à compléter » pour celles qui manquent" do
    get confidentialite_path
    assert_response :success
    assert_select "h2", "Confidentialité"
    # le serveur peut lire les poèmes : la page le dit, et offre de s'en passer
    assert_match "pas chiffré de bout en bout", response.body
    assert_select "a[href='https://codeberg.org/anantone/atelier-app']"
    assert_select "a[href$='/installer-chez-soi.md']", "faire tourner sur votre propre ordinateur"
    assert_path_exists Rails.root.join("installer-chez-soi.md")
    mentions = Rails.application.config_for(:atelier)
    cles = %i[responsable contact hebergeur duree_journaux]
    cles.each do |cle|
      assert_includes response.body, ERB::Util.html_escape(mentions[cle]) if mentions[cle].present?
    end
    assert_select "mark", cles.count { |cle| mentions[cle].blank? }
  end

  test "les pages fixes ne chargent pas l'éditeur, seulement Turbo" do
    get a_propos_path
    assert_select "script[src*='editeur']", false
    assert_select "script[src*='application']"
    assert_select "body[data-turbo]", false
  end

  test "application Android : pas d'entête web, la barre native en tient lieu" do
    get a_propos_path
    assert_select "header.bar"
    get a_propos_path, headers: { "User-Agent" => "Mozilla/5.0 (Linux; Android 14) Chrome/131.0 Mobile Hotwire Native Android/1.4.0" }
    assert_select "header.bar", false
    assert_select "body.natif"
  end

  test "l'éditeur coupe Turbo et se recharge quand une visite y revient" do
    get root_path
    assert_select "body[data-turbo='false']"
    assert_select "meta[name='turbo-visit-control'][content='reload']"
    assert_select "body.natif", false
  end

  test "les réglages, et non l'éditeur, disent que le serveur analyse le poème, avec un lien vers Confidentialité" do
    get root_path
    assert_select "#settings-view a[href='#{confidentialite_path}']"
    assert_select "#editor-view a[href='#{confidentialite_path}']", false
  end
end
