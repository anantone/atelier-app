ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

module ActiveSupport
  class TestCase
    # Pas de tests en parallèle : Rails les répartit en processus forkés au-delà
    # de 50 tests, et un fork hérite de l'état d'espeak-ng (phonemizer_ffi) et
    # du verrou de l'Analyseur, ce qui bloque la suite. Elle tient en
    # quelques secondes dans un seul processus.
    parallelize(workers: 1)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Add more helper methods to be used by all tests here...
  end
end
