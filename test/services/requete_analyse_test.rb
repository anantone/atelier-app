require "test_helper"

class RequeteAnalyseTest < ActiveSupport::TestCase
  test "la date au bas du poème n'est pas un vers ; ailleurs, elle reste" do
    [ "24/12/26", " 3/1/2026 ", "1-2/3/2026", "30/12/2025 - 2/1/2026", "*24/12/2026*", "_24/12/2026_" ].each do |date|
      assert_equal [ "Un vers", "", "", "" ], RequeteAnalyse.new({ "lines" => [ "Un vers", "", date, "" ] }).lignes, date
    end
    [ [ "24/12/26", "Un vers" ], [ "Un vers", "le 24/12/26" ], [ "Un vers", "31/13/2026" ], [ "Un vers", "2026" ] ].each do |lignes|
      assert_equal lignes, RequeteAnalyse.new({ "lines" => lignes }).lignes
    end
  end

  test "valeurs par défaut" do
    req = RequeteAnalyse.new({ "lines" => [ "Mon enfant, ma sœur," ] })
    assert_equal "auto", req.mode
    assert_equal "soutenu", req.registre
    assert_equal "auto", req.calibration
    assert_equal({}, req.poids)
  end

  test "le français et sa ponctuation passent, tabulation comprise" do
    ligne = "Ô\tcœur, l'été — « où ? » (Ægée) : ÿ… “ça” ‘là’ ; fine\u202F! *"
    req = RequeteAnalyse.new({ "lines" => [ ligne ] })
    assert_equal ligne.tr("\t", " "), req.lignes.first
  end

  test "les chiffres passent, tels quels" do
    lignes = [ "Le soir de mes 41 ans,", "600 000 habitants, 1,5 cm, 1h23, en 1914" ]
    assert_equal lignes, RequeteAnalyse.new({ "lines" => lignes }).lignes
  end

  test "un chiffre dans une lecture corrigée est refusé" do
    erreur = assert_raises(RequeteAnalyse::Invalide) do
      RequeteAnalyse.new({ "lines" => [ "mes 41 ans" ], "transcriptions" => { "mes 41 ans" => "me-ka-ʁɑ̃t-1" } })
    end
    assert_match(/« 1 »/, erreur.message)
  end

  test "caractères hors du français refusés, avec la ligne et le caractère" do
    {
      "Mon enfant 🌹" => /ligne 2 : le caractère « 🌹 »/,
      "Mon\u0000 enfant" => /U\+0000/,
      "ma\u200b sœur" => /U\+200B/,
      "e\u0301té" => /U\+0301/,
      "señor" => /« ñ »/,
      "你好" => /« 你 »/,
      "a\u202Eb" => /U\+202E/
    }.each do |vers, message|
      erreur = assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => [ "Ma sœur", vers ] }) }
      assert_match message, erreur.message
    end
  end

  test "mots de plus de 40 caractères refusés, apostrophes et traits d'union compris" do
    assert RequeteAnalyse.new({ "lines" => [ "anticonstitutionnellement c'est-à-dire qu'est-ce-que" ] })
    [ "a" * 41, "l'" * 21, "a-" * 21 ].each do |mot|
      erreur = assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => [ "Le #{mot} ici" ] }) }
      assert_match(/ligne 1 : mot trop long/, erreur.message)
    end
  end

  test "UTF-8 invalide refusé" do
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => [ "abc\xFFdef".b ] }) }
  end

  test "lectures corrigées : API du français seulement" do
    req = RequeteAnalyse.new({ "lines" => [ "Mon enfant" ], "transcriptions" => { "Mon enfant" => "mɔ̃-nɑ̃-ˈfɑ̃" } })
    assert_equal({ "Mon enfant" => "mɔ̃-nɑ̃-ˈfɑ̃" }, req.transcriptions)
    erreur = assert_raises(RequeteAnalyse::Invalide) do
      RequeteAnalyse.new({ "lines" => [ "Mon enfant" ], "transcriptions" => { "Mon enfant" => "mon-en-fant<b>" } })
    end
    assert_match(/« < ».*API/, erreur.message)
    req = RequeteAnalyse.new({ "lines" => [ "a" ], "transcriptions" => { "🌹" => "a" } })
    assert_equal({}, req.transcriptions)
  end

  test "valeurs hors liste refusées" do
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => [ "a" ], "mode" => "<script>" }) }
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => [ "a" ], "calibration" => "../../etc/passwd" }) }
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => [ { "a" => 1 } ] }) }
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => "a" }) }
  end

  test "l'ancienne clé patterns_rythmiques est lue comme motifs_rythmiques" do
    req = RequeteAnalyse.new({ "lines" => [ "a" ], "weights" => { "patterns_rythmiques" => 2 } })
    assert_equal({ motifs_rythmiques: 2.0 }, req.poids)
  end

  test "poids bornés, clés inconnues ignorées, non-nombres refusés" do
    req = RequeteAnalyse.new({ "lines" => [ "a" ], "weights" => { "rimes" => 99, "echos" => -1, "autre" => 1 } })
    assert_equal({ rimes: 3.0, echos: 0.0 }, req.poids)
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => [ "a" ], "weights" => { "rimes" => "NaN" } }) }
  end

  test "tailles bornées" do
    assert_raises(RequeteAnalyse::TropGrande) { RequeteAnalyse.new({ "lines" => Array.new(201, "a") }) }
    assert_raises(RequeteAnalyse::TropGrande) { RequeteAnalyse.new({ "lines" => [ "a" * 301 ] }) }
    assert_raises(RequeteAnalyse::TropGrande) { RequeteAnalyse.new({ "lines" => Array.new(200, ("a" * 9 + " ") * 6 + "a") }) }
  end

  test "versions : ligne dans le poème, nombre et budget bornés" do
    base = { "lines" => [ "Mon enfant" ], "line" => 0 }
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new(base.merge("line" => 1, "candidates" => [ "x" ]), variantes: true) }
    assert_raises(RequeteAnalyse::TropGrande) { RequeteAnalyse.new(base.merge("candidates" => Array.new(21, "x")), variantes: true) }
    long = { "lines" => Array.new(200, ("a" * 9 + " ") * 6), "line" => 0 }
    assert_raises(RequeteAnalyse::TropGrande) { RequeteAnalyse.new(long.merge("candidates" => Array.new(6, "x")), variantes: true) }
    assert_equal 5, RequeteAnalyse.new(long.merge("candidates" => Array.new(5, "x")), variantes: true).candidats.size
  end

  test "apport : ligne exigée, dans le poème" do
    assert_equal 1, RequeteAnalyse.new({ "lines" => %w[a b], "line" => 1 }, apport: true).ligne
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => %w[a b] }, apport: true) }
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => %w[a b], "line" => 2 }, apport: true) }
  end

  test "clé de cache : ce dont dépend l'analyse, pas la ligne demandée" do
    cle = ->(params, **o) { RequeteAnalyse.new({ "lines" => %w[a b] }.merge(params), **o).cle }
    assert_equal cle.({}), cle.({ "line" => 1 }, apport: true)
    assert_equal cle.({ "weights" => { "rimes" => 1, "echos" => 2 } }), cle.({ "weights" => { "echos" => 2, "rimes" => 1 } })
    [ { "lines" => %w[a c] }, { "mode" => "classique" }, { "registre" => "parle" }, { "calibration" => "none" },
      { "weights" => { "rimes" => 2 } }, { "transcriptions" => { "a" => "a" } } ].each do |autre|
      assert_not_equal cle.({}), cle.(autre), autre.inspect
    end
  end
end
