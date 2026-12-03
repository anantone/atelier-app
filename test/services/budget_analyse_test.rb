require "test_helper"

class BudgetAnalyseTest < ActiveSupport::TestCase
  setup { @magasin = ActiveSupport::Cache::MemoryStore.new }

  test "épuisé une fois le budget de la minute atteint, par demandeur" do
    max = BudgetAnalyse::FENETRES[:minute].last
    budget = BudgetAnalyse.new(@magasin, "ip:1.2.3.4")
    assert_not budget.epuise?
    budget.ajouter(max - 1)
    assert_not budget.epuise?
    budget.ajouter(1)
    assert budget.epuise?
    assert_not BudgetAnalyse.new(@magasin, "ip:5.6.7.8").epuise?
  end

  test "la fenêtre suivante repart de zéro" do
    budget = BudgetAnalyse.new(@magasin, "ip:1.2.3.4")
    budget.ajouter(BudgetAnalyse::FENETRES[:minute].last)
    travel 61.seconds do
      assert_not budget.epuise?
    end
  end

  test "épuisé aussi par la fenêtre de l'heure" do
    budget = BudgetAnalyse.new(@magasin, "ip:1.2.3.4")
    max = BudgetAnalyse::FENETRES[:heure].last
    travel_to(Time.utc(2026, 12, 3, 10, 0, 0)) { budget.ajouter(max) }
    travel_to(Time.utc(2026, 12, 3, 10, 5, 0)) { assert budget.epuise? } # autre minute, même heure
    travel_to(Time.utc(2026, 12, 3, 11, 0, 0)) { assert_not budget.epuise? }
  end

  test "0 ms (réponse en cache) : aucune écriture" do
    magasin = ActiveSupport::Cache::MemoryStore.new
    budget = BudgetAnalyse.new(magasin, "ip:1.2.3.4")
    budget.ajouter(0)
    assert_equal 0, magasin.instance_variable_get(:@data).size
    budget.ajouter(0.2) # arrondi à 1 ms
    assert_equal 2, magasin.instance_variable_get(:@data).size
  end
end
