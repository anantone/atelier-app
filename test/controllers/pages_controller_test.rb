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
    mentions = Rails.application.config_for(:atelier)
    cles = %i[responsable contact hebergeur duree_journaux]
    cles.each do |cle|
      assert_includes response.body, ERB::Util.html_escape(mentions[cle]) if mentions[cle].present?
    end
    assert_select "mark", cles.count { |cle| mentions[cle].blank? }
  end

  test "les pages fixes ne chargent pas l'éditeur" do
    get a_propos_path
    assert_select "script", false
  end
end
