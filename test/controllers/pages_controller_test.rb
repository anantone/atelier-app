require "test_helper"

class PagesControllerTest < ActionDispatch::IntegrationTest
  test "À propos" do
    get a_propos_path
    assert_response :success
    assert_select "h2", "À propos de l'atelier"
    assert_select "a[href='https://git.unicaen.fr/malherbe/corpus']"
  end

  test "Confidentialité, avec les mentions manquantes marquées" do
    get confidentialite_path
    assert_response :success
    assert_select "h2", "Confidentialité"
    assert_select "mark", "à compléter"
  end

  test "les pages fixes ne chargent pas l'éditeur" do
    get a_propos_path
    assert_select "script", false
  end
end
