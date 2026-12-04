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

  # En développement, l'application n'accepte que ses hôtes (config.hosts) :
  # visées ailleurs, toutes les demandes de préchauffage reviennent en 403.
  test "les demandes visent un hôte que l'application accepte" do
    hotes = Rails.application.config.hosts
    avant = hotes.dup
    hotes.clear
    assert_equal "localhost", Prechauffage.hote
    hotes.replace([ IPAddr.new("127.0.0.1"), ".localhost" ])
    assert_equal "localhost", Prechauffage.hote
    hotes.replace([ "atelier-poetique.org" ])
    assert_equal "atelier-poetique.org", Prechauffage.demande("/api/analyse", {})["HTTP_HOST"]
  ensure
    hotes.replace(avant)
  end
end
