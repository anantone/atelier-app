# Durée de la demande la plus courante de l'éditeur : un vers modifié dans un
# poème déjà analysé, puis l'apport de ce vers ; et la première analyse, à
# froid. À comparer avant et après un changement de scansion ou de claudel.
#
#   RUBY_YJIT_ENABLE=1 bin/rails runner script/duree_edition.rb [exemple|fichier.txt] [tours] [mode]
#   BUNDLE_GEMFILE=Gemfile RUBY_YJIT_ENABLE=1 bin/rails runner script/duree_edition.rb 3   # gems publiés
#
# exemple : rang dans config/exemples.yml (3 par défaut, 70 vers).
require "json"
source = ARGV[0] || "3"
tours = Integer(ARGV[1] || 30)
if source.match?(/\A\d+\z/)
  ex = Exemples.tous[Integer(source)]
  params = Exemples.parametres(ex)
  titre = ex[:titre]
else
  lignes = File.read(source, encoding: "UTF-8").scrub.unicode_normalize(:nfc).lines.map(&:strip).reject(&:empty?)
  lignes = lignes.reject { _1.match?(RequeteAnalyse::HORS_VERS) || _1.match?(RequeteAnalyse::MOT_TROP_LONG) }.first(200)
  params = { "lines" => lignes, "mode" => ARGV[2] || "auto", "registre" => "soutenu", "calibration" => "reference", "transcriptions" => {} }
  titre = "fichier (#{lignes.size} vers)"
end
t = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
a = Analyseur.new(duree_max: 300.0, cache_max: 16)
d = t.call
rep = a.analyser(RequeteAnalyse.new(params))
froid = t.call - d
mots = %w[doucement lentement toujours encore soudain parfois jamais ailleurs longtemps demain]
indices = params["lines"].each_index.reject { |i| params["lines"][i].strip.empty? }
essai = lambda do |k|
  l = params["lines"].dup
  i = indices[(k * 7) % indices.size]
  l[i] = "#{l[i]} #{mots[k % mots.size]} #{mots[(k / mots.size + 3) % mots.size]}"
  [ params.merge("lines" => l), i ]
end
12.times { |k| p2, i = essai.call(500 + k); a.analyser(RequeteAnalyse.new(p2)); a.apport(RequeteAnalyse.new(p2.merge("line" => i), apport: true)) }
an = []
ap = []
GC.start
alloc = GC.stat(:total_allocated_objects)
tours.times do |k|
  p2, i = essai.call(k)
  r1 = RequeteAnalyse.new(p2)
  d = t.call; JSON.generate(a.analyser(r1)); an << t.call - d
  r2 = RequeteAnalyse.new(p2.merge("line" => i), apport: true)
  d = t.call; a.apport(r2); ap << t.call - d
end
med = ->(x) { (x.sort[x.size / 2] * 1000).round }
yjit = defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled? ? "YJIT" : "sans YJIT"
puts format("%-34s %-9s scansion %s claudel %s | %s | à froid %4d ms | un vers modifié %4d ms | apport %4d ms | %.2f M objets/tour",
            titre[0, 34], "(#{rep[:mode]})", Scansion::VERSION, Claudel::VERSION, yjit, froid * 1000, med.(an), med.(ap),
            (GC.stat(:total_allocated_objects) - alloc) / tours / 1e6)
