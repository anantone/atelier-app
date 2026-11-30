require "test_helper"

class ExemplesTest < ActiveSupport::TestCase
  test "chaque exemple passe les vérifications d'une analyse et s'analyse" do
    assert Exemples.tous.any?
    Exemples.tous.each do |e|
      assert e[:titre].present?, e.inspect
      req = RequeteAnalyse.new({ "lines" => e[:texte].split("\n"), "mode" => e[:mode] || "auto" })
      assert Analyseur.instance.analyser(req)[:verses].any?, e[:titre]
    end
  end
end
