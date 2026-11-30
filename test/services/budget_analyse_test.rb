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
end
