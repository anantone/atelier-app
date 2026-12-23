require "test_helper"

class CalibrationImporteeTest < ActiveSupport::TestCase
  REFERENCE = File.read(File.join(Gem.loaded_specs.fetch("claudel").full_gem_path, "data", "calibration.json"))

  def modifier = JSON.parse(REFERENCE).tap { |d| yield d }.then { JSON.generate(_1) }

  test "un fichier de claudel --calibrer est accepté et donne une forme compacte" do
    cal = CalibrationImportee.depuis_fichier(REFERENCE)
    # le n du fichier livré, quel qu'il soit (il change à chaque recalibration de claudel)
    assert_equal JSON.parse(REFERENCE)["n"], cal.n
    assert cal.n.positive?
    assert_equal %i[rimes echos insistances motifs_rythmiques], cal.stats.keys
    assert_equal cal.compacte, CalibrationImportee.depuis_compacte(JSON.parse(JSON.generate(cal.compacte))).compacte
  end

  test "une calibration d'avant le changement de nom (patterns_rythmiques) est acceptée" do
    ancienne = modifier { |d| d["stats"]["patterns_rythmiques"] = d["stats"].delete("motifs_rythmiques") }
    cal = CalibrationImportee.depuis_fichier(ancienne)
    assert_equal CalibrationImportee.depuis_fichier(REFERENCE).compacte, cal.compacte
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

  test "les centiles d'un fichier passent dans la forme compacte et donnent des rangs centiles" do
    contenu = modifier do |d|
      d["stats"].each_value { |st| st["centiles"] = (0..100).map { _1 / 1000.0 } }
      d["centiles_score"] = (0..100).map { (_1 - 50) / 10.0 }
    end
    compacte = JSON.parse(JSON.generate(CalibrationImportee.depuis_fichier(contenu).compacte))
    assert_equal 101, compacte["centiles_score"].size
    res = Analyseur.instance.analyser(RequeteAnalyse.new({ "lines" => [ "Mon enfant, ma sœur,", "Songe à la douceur" ],
                                                           "calibration" => "importee",
                                                           "calibration_importee" => compacte }))
    assert res[:criteria].all? { _1[:percentile].between?(0, 100) }
    assert res[:percentile].between?(0, 100)
  end

  test "l'ajustement du rythme à la longueur des vers (claudel 1.0) passe dans la forme compacte" do
    contenu = modifier do |d|
      st = d["stats"]["motifs_rythmiques"]
      st["ajustement_longueur"] = { "pente" => 0.04, "log_moyen" => 2.2 }
      st["centiles"] = (0..100).map { (_1 - 10) / 1000.0 } # densités ajustées sous 0 permises
    end
    compacte = CalibrationImportee.depuis_fichier(contenu).compacte
    assert_equal({ pente: 0.04, log_moyen: 2.2 }, compacte[:stats][:motifs_rythmiques][:ajustement_longueur])
    assert_nil compacte[:stats][:rimes][:ajustement_longueur]
    retour = CalibrationImportee.depuis_compacte(JSON.parse(JSON.generate(compacte)))
    assert_equal compacte, retour.compacte
  end

  test "les classes de mètre d'une calibration classique passent, et donnent les scores de la calibration livrée" do
    classique = File.read(File.join(Gem.loaded_specs.fetch("claudel").full_gem_path, "data", "calibration_classique.json"))
    compacte = JSON.parse(JSON.generate(CalibrationImportee.depuis_fichier(classique).compacte))
    assert_equal JSON.parse(classique)["classes"].transform_values { _1["n"] }, compacte["classes"].transform_values { _1["n"] }
    courts = [ "Les sanglots longs", "Des violons", "De l'automne" ]
    longs = [ "Il neigeait. On était vaincu par sa conquête.", "Pour la première fois l'aigle baissait la tête." ]
    [ courts, longs ].each do |lignes|
      params = { "lines" => lignes, "mode" => "classique" }
      livree = Analyseur.instance.analyser(RequeteAnalyse.new(params.merge("calibration" => "classique")))
      importee = Analyseur.instance.analyser(RequeteAnalyse.new(params.merge("calibration" => "importee", "calibration_importee" => compacte)))
      assert_in_delta livree[:score], importee[:score], 1e-12
    end
  end

  test "fichiers refusés, avec un message clair" do
    {
      "pas du JSON" => /mal formé/,
      "[1, 2]" => /pas une calibration/,
      ("{\"a\":" * 50) + "1" + ("}" * 50) => /mal formé/,
      " " * 70_000 => /trop gros/,
      modifier { _1["stats"]["rimes"]["centiles"] = [ 0.1 ] * 100 } => /centiles de « rimes »/,
      modifier { |d| d["stats"]["rimes"]["centiles"] = (0..100).map { 1.0 - (_1 / 100.0) } } => /centiles de « rimes »/,
      modifier { _1["centiles_score"] = [ "1" ] * 101 } => /centiles de « score »/,
      modifier { _1["reglages"]["lambda_rime"] = 9.0 } => /autres réglages/,
      modifier { _1.delete("reglages") } => /autres réglages/,
      modifier { _1["stats"].delete("echos") } => /« echos » manquant/,
      modifier { _1["stats"]["autre"] = {} } => /critère inconnu/,
      modifier { _1["stats"]["rimes"]["ecart_type"] = 0 } => /ecart_type de « rimes »/,
      modifier { _1["stats"]["rimes"]["moyenne"] = "0.1" } => /moyenne de « rimes »/,
      modifier { _1["stats"]["rimes"]["moyenne"] = 1e300 } => /moyenne de « rimes »/,
      modifier { _1["n"] = 0 } => /nombre de poèmes/,
      modifier { _1["classes"] = { "courts" => {} } } => /classes de mètre/,
      modifier { _1["classes"] = { "courts" => { "n" => 3 }, "longs" => {} } } => /stats/,
      modifier { _1["n"] = 1.5 } => /nombre de poèmes/,
      modifier { _1["stats"]["motifs_rythmiques"]["ajustement_longueur"] = [ 1 ] } => /ajustement_longueur/,
      modifier { _1["stats"]["motifs_rythmiques"]["ajustement_longueur"] = { "pente" => 0.05, "log_moyen" => -1 } } =>
        /log_moyen/
    }.each do |contenu, message|
      erreur = assert_raises(RequeteAnalyse::Invalide) { CalibrationImportee.depuis_fichier(contenu) }
      assert_match message, erreur.message
    end
  end

  # La calibration livrée (claudel 0.9.1 et suivantes) est faite avec les
  # accents de diction, comme les analyses de l'atelier.
  test "avec les accents de diction, l'import demande une calibration faite avec (claudel --diction)" do
    ancienne = Rails.configuration.x.accents_diction
    sans = modifier { _1["reglages"].except!("diction", "poids_diction") }
    assert CalibrationImportee.depuis_fichier(REFERENCE)
    message = assert_raises(RequeteAnalyse::Invalide) { CalibrationImportee.depuis_fichier(sans) }.message
    assert_match(/autres réglages/, message)
    assert_match(/claudel --diction --nombres tous --calibrer/, message)
    Rails.configuration.x.accents_diction = false
    assert CalibrationImportee.depuis_fichier(sans)
    assert_raises(RequeteAnalyse::Invalide) { CalibrationImportee.depuis_fichier(REFERENCE) }
  ensure
    Rails.configuration.x.accents_diction = ancienne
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
