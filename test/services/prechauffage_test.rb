require "test_helper"

class PrechauffageTest < ActiveSupport::TestCase
  test "exemples en cache et vraies demandes servies, sans erreur notée" do
    sortie = StringIO.new
    journal = Logger.new(sortie)
    assert_operator Prechauffage.lancer(journal: journal), :>, 0
    assert_no_match(/WARN/, sortie.string)
    assert_match(/préchauffage du worker/, sortie.string)
  ensure
    Api::BaseController::MAGASIN_DEBIT.clear
  end
end
