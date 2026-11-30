require "test_helper"

class CalibrationImporteeTest < ActiveSupport::TestCase
  REFERENCE = File.read(File.join(Gem.loaded_specs.fetch("claudel").full_gem_path, "data", "calibration.json"))

  def modifier = JSON.parse(REFERENCE).tap { |d| yield d }.then { JSON.generate(_1) }

  test "un fichier de claudel --calibrer est accepté et donne une forme compacte" do
    cal = CalibrationImportee.depuis_fichier(REFERENCE)
    assert_equal 4428, cal.n
    assert_equal %i[rimes echos insistances patterns_rythmiques], cal.stats.keys
    assert_equal cal.compacte, CalibrationImportee.depuis_compacte(JSON.parse(JSON.generate(cal.compacte))).compacte
  end

  test "la forme compacte donne les mêmes scores que la calibration livrée" do
    compacte = JSON.parse(JSON.generate(CalibrationImportee.depuis_fichier(REFERENCE).compacte))
    lignes = [ "Mon enfant, ma sœur,", "Songe à la douceur" ]
    livree = Analyseur.instance.analyser(RequeteAnalyse.new({ "lines" => lignes, "calibration" => "reference" }))
    importee = Analyseur.instance.analyser(RequeteAnalyse.new({ "lines" => lignes, "calibration" => "importee",
                                                                  "calibration_importee" => compacte }))
    assert_in_delta livree[:score], importee[:score], 1e-12
    assert importee[:calibrated]
  end

  test "fichiers refusés, avec un message clair" do
    {
      "pas du JSON" => /mal formé/,
      "[1, 2]" => /pas une calibration/,
      ("{\"a\":" * 50) + "1" + ("}" * 50) => /mal formé/,
      " " * 17_000 => /trop gros/,
      modifier { _1["reglages"]["lambda_rime"] = 9.0 } => /autres réglages/,
      modifier { _1.delete("reglages") } => /autres réglages/,
      modifier { _1["stats"].delete("echos") } => /« echos » manquant/,
      modifier { _1["stats"]["autre"] = {} } => /critère inconnu/,
      modifier { _1["stats"]["rimes"]["ecart_type"] = 0 } => /ecart_type de « rimes »/,
      modifier { _1["stats"]["rimes"]["moyenne"] = "0.1" } => /moyenne de « rimes »/,
      modifier { _1["stats"]["rimes"]["moyenne"] = 1e300 } => /moyenne de « rimes »/,
      modifier { _1["n"] = 0 } => /nombre de poèmes/,
      modifier { _1["n"] = 1.5 } => /nombre de poèmes/
    }.each do |contenu, message|
      erreur = assert_raises(RequeteAnalyse::Invalide) { CalibrationImportee.depuis_fichier(contenu) }
      assert_match message, erreur.message
    end
  end

  test "une demande d'analyse avec une calibration importée invalide est refusée" do
    assert_raises(RequeteAnalyse::Invalide) do
      RequeteAnalyse.new({ "lines" => [ "a" ], "calibration" => "importee" })
    end
    assert_raises(RequeteAnalyse::Invalide) do
      RequeteAnalyse.new({ "lines" => [ "a" ], "calibration" => "importee",
                           "calibration_importee" => { "n" => 3, "stats" => { "rimes" => { "moyenne" => Float::NAN } } } })
    end
  end
end
