# Gemfile.local (scansion et claudel pris dans ../gems) en développement et en
# test, quand les copies de travail sont là ; sinon le Gemfile, aux versions
# publiées (image Docker, RAILS_ENV=production, clone sans ../gems).
# BUNDLE_GEMFILE l'emporte.
ENV["BUNDLE_GEMFILE"] ||= begin
  local = File.expand_path("../Gemfile.local", __dir__)
  gems = File.expand_path("../../gems/scansion", __dir__)
  if ENV["RAILS_ENV"] != "production" && File.exist?(local) && Dir.exist?(gems)
    local
  else
    File.expand_path("../Gemfile", __dir__)
  end
end

require "bundler/setup" # Set up gems listed in the Gemfile.
require "bootsnap/setup" # Speed up boot time by caching expensive operations.
