require "test_helper"

# Jointures entre l'atelier, claudel et scansion : ce que l'atelier suppose
# des deux gems, vérifié sur ceux qui sont chargés (copies de travail ou
# versions publiées). Un test qui casse ici dit que l'un des trois a changé
# sans les autres.
class JointuresTest < ActiveSupport::TestCase
  POEME = [ "Mon enfant, ma sœur,", "Songe à la douceur", "", "D'aller là-bas vivre ensemble !" ].freeze

  def analyse(params) = Analyseur.instance.analyser(RequeteAnalyse.new(params))

  # Un critère de plus dans claudel manquerait aux poids, aux étiquettes et
  # aux calibrations importées (Claudel::Calibration#centrer_reduire le
  # refuserait à chaque score).
  test "les critères de l'atelier sont ceux de claudel, anciens noms compris" do
    cles = Claudel::Criteres.tous.map(&:cle)
    assert_equal cles, Analyseur::ETIQUETTES_CRITERES.keys
    assert_equal cles, CalibrationImportee::CRITERES
    assert_equal Claudel::Criteres::ANCIENNES_CLES, Analyseur::ANCIENNES_CLES_CRITERES
  end

  # L'atelier ne compare pas les réglages d'une calibration livrée aux siens
  # (claudel en ligne de commande le fait, et prévient) : avec d'autres
  # réglages, les scores seraient faux sans que rien ne le dise.
  test "les calibrations livrées sont faites avec la lecture et les réglages de l'atelier" do
    assert Analyseur.diction?, "les calibrations de claudel sont faites avec les accents de diction"
    dossier = File.join(Gem.loaded_specs.fetch("claudel").full_gem_path, "data")
    Analyseur::FICHIERS_CALIBRATION.each do |nom, fichier|
      calibration = Claudel::Calibration.charger(File.join(dossier, fichier))
      assert Scansion.avec_diction { calibration.correspond?({}) }, "#{nom} : faite avec d'autres réglages"
      assert_equal Analyseur::ETIQUETTES_CRITERES.keys, calibration.stats.keys, nom
    end
  end

  test "chaque régime et chaque registre de l'atelier se lit" do
    RequeteAnalyse::MODES.product(RequeteAnalyse::REGISTRES) do |mode, registre|
      rep = analyse("lines" => POEME, "mode" => mode, "registre" => registre)
      assert_includes %i[classique contemporain], rep[:mode], "#{mode}, #{registre}"
      assert_equal 3, rep[:verses].size
    end
  end

  # Un clic sur une syllabe renvoie la lecture affichée comme lecture
  # corrigée : un son que RequeteAnalyse refuserait bloquerait toutes les
  # analyses suivantes du poème (422).
  test "la lecture affichée ne porte que des sons permis dans une lecture corrigée" do
    Exemples.tous.each do |ex|
      analyse(Exemples.parametres(ex))[:verses].each do |v|
        assert_no_match RequeteAnalyse::HORS_LECTURE, v[:reading], "#{ex[:titre]}, ligne #{v[:line] + 1}"
      end
    end
  end

  # Analyseur#decoupe_diction refait le compte de claudel (mesures des
  # groupes, mesures fines au poids poids_diction, échos en entier) pour
  # l'afficher par vers : les deux doivent rester d'accord.
  test "la régularité affichée d'un vers est celle que claudel compte" do
    pas_min = Claudel::Criteres::MotifsRythmiques::DEFAUTS.fetch(:pas_min)
    Exemples.tous.each do |ex|
      rep = analyse(Exemples.parametres(ex))
      comptes = Hash.new(0.0)
      rep[:rhythm].each { |m| comptes[m[:verses].first] += m[:total] if m[:type] == :vers }
      rep[:verses].each_with_index do |v, i|
        affichee = v[:regularity] + (v[:mesures_diction] ? v[:gain_diction] : 0)
        part = [ v[:count].fdiv(pas_min), 1.0 ].min # vers courts : comptés en partie
        # gain_diction est arrondi au dixième
        assert_in_delta comptes[i], affichee * part, 0.051, "#{ex[:titre]}, vers #{i + 1}"
      end
    end
  end
end
