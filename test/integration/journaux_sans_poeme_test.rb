require "test_helper"

# La page Confidentialité le promet : le texte des poèmes n'est jamais dans
# les journaux, même quand le message d'une erreur le cite.
class JournauxSansPoemeTest < ActionDispatch::IntegrationTest
  test "refus dont le message cite le poème : l'auteur le lit, pas le journal" do
    mot = "motsecret" * 6
    journal = journal_de { post api_analyse_path, params: { lines: [ mot ] }, as: :json }
    assert_response :unprocessable_content
    assert_match "motsecret", response.parsed_body["error"]
    assert_match "RequeteAnalyse::Invalide", journal
    assert_no_match(/motsecret/, journal)
  end

  test "erreur imprévue qui cite le poème : 500, la classe et la pile sans le message" do
    analyseur = Analyseur.instance
    analyseur.define_singleton_method(:analyser) { |_| raise ArgumentError, "text: motsecret" }
    journal = journal_de { post api_analyse_path, params: { lines: [ "un motsecret" ] }, as: :json }
    assert_response :internal_server_error
    assert_match "Erreur imprévue : ArgumentError", journal
    assert_no_match(/motsecret/, journal + response.body)
  ensure
    analyseur.singleton_class.remove_method(:analyser)
  end

  private

  # Ce que Rails journalise pendant le bloc, au niveau de la production.
  def journal_de
    sortie = StringIO.new
    temoin = ActiveSupport::Logger.new(sortie, level: :info)
    Rails.logger.broadcast_to(temoin)
    yield
    sortie.string
  ensure
    Rails.logger.stop_broadcasting_to(temoin)
  end
end
