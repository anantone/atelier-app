require "test_helper"

class ExemplesTest < ActiveSupport::TestCase
  test "chaque exemple passe les vérifications d'une analyse et s'analyse" do
    assert Exemples.tous.any?
    Exemples.tous.each do |e|
      assert e[:titre].present?, e.inspect
      assert e[:calibration], "#{e[:titre]} : calibration manquante ou inconnue (reference, moderne, classique)"
      req = RequeteAnalyse.new({ "lines" => e[:texte].split("\n"), "mode" => e[:mode] || "auto",
                                 "calibration" => e[:calibration] })
      resultat = Analyseur.instance.analyser(req)
      assert resultat[:verses].any?, e[:titre]
      assert resultat[:calibrated], e[:titre]
    end
  end
end
