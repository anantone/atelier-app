require "test_helper"

class RedirectionWwwTest < ActionDispatch::IntegrationTest
  test "www renvoie vers le domaine principal, même chemin et même requête" do
    host! "www.atelier-poetique.org"
    get "/"
    assert_redirected_to "http://atelier-poetique.org/"
    assert_response :moved_permanently
    get "/a-propos?x=1"
    assert_redirected_to "http://atelier-poetique.org/a-propos?x=1"
    post "/api/analyse", params: { lines: [ "a" ] }, as: :json
    assert_response :moved_permanently
  end

  test "le domaine principal n'est pas redirigé" do
    host! "atelier-poetique.org"
    get "/a-propos"
    assert_response :success
  end
end
