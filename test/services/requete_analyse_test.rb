require "test_helper"

class RequeteAnalyseTest < ActiveSupport::TestCase
  test "valeurs par défaut" do
    req = RequeteAnalyse.new({ "lines" => [ "Mon enfant, ma sœur," ] })
    assert_equal "auto", req.mode
    assert_equal "soutenu", req.registre
    assert_equal "reference", req.calibration
    assert_equal({}, req.poids)
  end

  test "les caractères indésirables deviennent des espaces, à longueur égale" do
    ligne = "Mon\u0000 enf\u0007ant‮,\tma​ sœur﻿"
    req = RequeteAnalyse.new({ "lines" => [ ligne ] })
    assert_equal ligne.length, req.lignes.first.length
    assert_no_match RequeteAnalyse::INDESIRABLES, req.lignes.first
    assert_not_includes req.lignes.first, "\t"
  end

  test "UTF-8 invalide nettoyé" do
    req = RequeteAnalyse.new({ "lines" => [ "abc\xFFdef".b ] })
    assert req.lignes.first.valid_encoding?
  end

  test "valeurs hors liste refusées" do
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => [ "a" ], "mode" => "<script>" }) }
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => [ "a" ], "calibration" => "../../etc/passwd" }) }
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => [ { "a" => 1 } ] }) }
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => "a" }) }
  end

  test "poids bornés, clés inconnues ignorées, non-nombres refusés" do
    req = RequeteAnalyse.new({ "lines" => [ "a" ], "weights" => { "rimes" => 99, "echos" => -1, "autre" => 1 } })
    assert_equal({ rimes: 3.0, echos: 0.0 }, req.poids)
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new({ "lines" => [ "a" ], "weights" => { "rimes" => "NaN" } }) }
  end

  test "tailles bornées" do
    assert_raises(RequeteAnalyse::TropGrande) { RequeteAnalyse.new({ "lines" => Array.new(201, "a") }) }
    assert_raises(RequeteAnalyse::TropGrande) { RequeteAnalyse.new({ "lines" => [ "a" * 301 ] }) }
    assert_raises(RequeteAnalyse::TropGrande) { RequeteAnalyse.new({ "lines" => Array.new(200, "a" * 61) }) }
  end

  test "versions : ligne dans le poème, nombre et budget bornés" do
    base = { "lines" => [ "Mon enfant" ], "line" => 0 }
    assert_raises(RequeteAnalyse::Invalide) { RequeteAnalyse.new(base.merge("line" => 1, "candidates" => [ "x" ]), variantes: true) }
    assert_raises(RequeteAnalyse::TropGrande) { RequeteAnalyse.new(base.merge("candidates" => Array.new(21, "x")), variantes: true) }
    long = { "lines" => Array.new(200, "a" * 60), "line" => 0 }
    assert_raises(RequeteAnalyse::TropGrande) { RequeteAnalyse.new(long.merge("candidates" => Array.new(6, "x")), variantes: true) }
    assert_equal 5, RequeteAnalyse.new(long.merge("candidates" => Array.new(5, "x")), variantes: true).candidats.size
  end
end
