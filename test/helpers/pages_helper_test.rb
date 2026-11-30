require "test_helper"

class PagesHelperTest < ActionView::TestCase
  test "mention vide marquée « à compléter »" do
    assert_equal "SSDNodes", mention("SSDNodes")
    assert_dom_equal "<mark>à compléter</mark>", mention("")
  end
end
