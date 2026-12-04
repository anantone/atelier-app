# Essai de robustesse de toute la chaîne (RequeteAnalyse -> Analyseur -> JSON),
# à refaire avant une mise en ligne : des centaines de poèmes absurdes mais
# permis (ponctuation seule, chiffres, mots de 40 lettres, 200 fois le même
# vers, lectures corrigées au hasard…), tirés au sort à partir d'une graine.
# Rien ne doit lever d'autre erreur que les refus prévus (demande invalide,
# poème hors de portée) ; les analyses qui dépassent DUREE secondes sont
# listées, ainsi que les plus lentes.
#
#   bin/rails runner script/essai_robustesse.rb            (GRAINE=1 CAS=1500 DUREE=20)
#   BUNDLE_GEMFILE=Gemfile bin/rails runner script/essai_robustesse.rb   # gems publiés
#
# Quelques minutes. Sortie 1 s'il y a une erreur imprévue.
require "json"
require "yaml"

graine = Integer(ENV.fetch("GRAINE", "1"))
cas_max = Integer(ENV.fetch("CAS", "1500"))
R = Random.new(graine)
DUREE = Float(ENV.fetch("DUREE", "20"))
A = Analyseur.new(duree_max: DUREE, cache_max: 0)
$stdout.sync = true

MIN = "abcdefghijklmnopqrstuvwxyzàâäæçéèêëîïôöœùûüÿ".chars
MAJ = "ABCDEFGHIJKLMNOPQRSTUVWXYZÀÂÄÆÇÉÈÊËÎÏÔÖŒÙÛÜŸ".chars
CHF = ("0".."9").to_a
ESP = [ " ", " ", " ", " ", "\t", " ", " ", " " ].freeze
PCT = %w[. , ; : ! ? … ' ’ ‘ " « » “ ” ( ) [ ] / * - ‐ ‑ – —].freeze
API = "abdefgijklmnopstuvwyzɑɛɔøœəʁʃʒɲŋɥɡʀrxhãẽĩõũ̃ː".chars
SEP_API = [ "-", "-", "-", "|", "/", " ", "ˈ", "ˌ", "'" ].freeze

exemples = YAML.safe_load_file(Rails.root.join("config/exemples.yml"))
LEX = (exemples.flat_map { |e| e["texte"].to_s.scan(/[\p{L}'’-]+/) } + %w[
  aujourd'hui est-il a-t-il va-t-elle qu'hier quelqu'un presqu'île grand'mère jusqu'à lorsqu'on puisqu'il
  c'est-à-dire peut-être y à ô oh eh hein h x II IV. XIV 1852 40 1h23 1,5 600 000 0 00 007 3e 1er 2ème
  l' d' j' qu' n' s' t' m' c' -t- -je -tu -il -on est-ce n'est-ce dis-je prends-le vas-y donne-m'en
  hélas hasard héros haute homme hier huit yeux yacht yoga oui ouïe inouï fluide ruine bruit suicide
  muet nuée jouer fouet lion nation violent chantent parlent couvent président fils tous plus os
  LinkedIn Peter Macbeth Mithridate éther Esther luths rythme punch few weekend football Schwarzenegger
  œuvre cœur sœur æ Æ Œ ÿ Ÿ aiguë ambiguïté naïf Noël maïs haïr
]).uniq.freeze

def mot_alea = Array.new(R.rand(1..12)) { (R.rand < 0.1 ? MAJ : MIN).sample(random: R) }.join

def ligne_alphabet(max = 300)
  n = R.rand(0..max)
  tout = MIN + MAJ + CHF + ESP + PCT
  Array.new(n) { R.rand < 0.18 ? ESP.sample(random: R) : tout.sample(random: R) }.join
end

def ligne_mots(max = 120)
  s = +""
  while s.length < max && R.rand > 0.08
    s << (R.rand < 0.75 ? LEX.sample(random: R) : mot_alea)
    s << (R.rand < 0.2 ? PCT.sample(random: R) : "") << (R.rand < 0.9 ? ESP.sample(random: R) : "")
  end
  s[0, 300]
end

def ligne_ponct = Array.new(R.rand(0..40)) { (PCT + ESP).sample(random: R) }.join
def ligne_chiffres = Array.new(R.rand(1..60)) { (CHF + CHF + [ " ", ",", ".", "h", " ", "-", "e" ]).sample(random: R) }.join
def ligne_repetee = ([ LEX.sample(random: R) ] * R.rand(1..60)).join(ESP.sample(random: R))[0, 300]

def lecture_alea
  Array.new(R.rand(0..40)) { R.rand < 0.3 ? SEP_API.sample(random: R) : API.sample(random: R) }.join
end

def poeme_alea
  n = [ 0, 1, 1, 2, 3, 4, 6, 8, 12, 14, 20, 40 ].sample(random: R)
  gen = [ :ligne_mots, :ligne_mots, :ligne_mots, :ligne_alphabet, :ligne_ponct, :ligne_chiffres, :ligne_repetee ]
  lignes = Array.new(n) do
    next "" if R.rand < 0.12

    send(gen.sample(random: R))
  end
  lignes = lignes.map { |l| l[0, 300] }
  lignes.pop while lignes.sum(&:length) > 12_000
  lignes
end

def params_alea
  lignes = poeme_alea
  p = { "lines" => lignes, "mode" => %w[auto auto classique contemporain].sample(random: R),
        "registre" => %w[soutenu soutenu parle].sample(random: R),
        "calibration" => %w[reference reference moderne classique none].sample(random: R) }
  if R.rand < 0.25
    p["weights"] = %w[rimes echos insistances patterns_rythmiques].to_h { |k| [ k, [ 0, 0, 0.5, 1, 3, 2.5 ].sample(random: R) ] }
  end
  if R.rand < 0.3 && lignes.any?
    p["transcriptions"] = lignes.sample(R.rand(1..3), random: R).to_h { |l| [ l, lecture_alea ] }
  end
  p
end

erreurs = Hash.new { |h, k| h[k] = [] }
trop_longs = []
refus = Hash.new(0)
durees = []
faits = 0

essayer = lambda do |etiquette, params|
  debut = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  begin
    req = RequeteAnalyse.new(params)
    rep = A.analyser(req)
    JSON.generate(rep)
    lignes = req.lignes
    if lignes.any? && R.rand < 0.35
      li = R.rand(lignes.size)
      JSON.generate(A.apport(RequeteAnalyse.new(params.merge("line" => li), apport: true)))
    end
    if lignes.any? && R.rand < 0.15
      li = R.rand(lignes.size)
      cands = Array.new(R.rand(1..3)) { [ ligne_mots, ligne_alphabet(80), "", ligne_ponct ].sample(random: R) }
      JSON.generate(A.variantes(RequeteAnalyse.new(params.merge("line" => li, "candidates" => cands), variantes: true)))
    end
    faits += 1
  rescue RequeteAnalyse::Invalide, Claudel::HorsDePortee => e
    refus[e.class.name] += 1
  rescue Analyseur::TropLongue
    trop_longs << etiquette
    puts "  trop long (> #{DUREE} s) : #{etiquette}"
  rescue StandardError, ScriptError, SystemStackError, NoMemoryError => e
    lieu = e.backtrace.find { |l| l.include?("/gems/") || l.include?("/app/") }.to_s.sub(/\A.*\/(gems|atelier-app)\//, "")
    erreurs["#{e.class}: #{e.message[0, 140]} @ #{lieu}"] << [ etiquette, params ]
  end
  durees << [ Process.clock_gettime(Process::CLOCK_MONOTONIC) - debut, etiquette, params["lines"].size, params["lines"].sum(&:length) ]
end

# ---- cas dirigés ---------------------------------------------------------------
base = { "mode" => "auto", "registre" => "soutenu", "calibration" => "reference" }
diriges = {
  "vide" => [],
  "lignes vides" => [ "", "   ", "\t" ],
  "une lettre" => [ "a" ],
  "ponctuation seule" => [ "...", "—", "« »", "(…)", "[*]", "/", "'", "’’’", "- - -" ],
  "apostrophes" => [ "l''ami", "'a", "a'", "qu'", "l'", "d'-", "-'-", "'’‘'" ],
  "tirets" => [ "-", "--", "a-", "-a", "a--b", "est-", "-t-il", "a-t-", "-t-", "‐‑–—" ],
  "chiffres seuls" => [ "1", "0", "007", "1852", "1 000 000", "1,5", "1h23", "9" * 30 ],
  "chiffres 300" => [ "9" * 300 ],
  "chiffres et lettres" => [ "j'en ai 40,", "le 3e jour", "1er mai", "2x4", "a1b2c3", "1h", "h1", "1,", ",1", "1-2-3" ],
  "nombres répétés" => [ ("12 " * 100)[0, 300] ] * 5,
  "romain" => [ "II", "IV.", "XIV", "MCMXCIX", "I", "L", "C", "V. ", " X " ],
  "majuscules" => [ "LA NUIT TOMBE SUR LA VILLE ENDORMIE", "ÉCOUTE ÂME ŒUVRE ÆTHER" ],
  "espaces rares" => [ "la nuit tombe ici\ttoujours" ],
  "mot de 40" => [ "a" * 40, "anticonstitutionnellement", ("ae" * 20), ("x" * 40), ("eu" * 20), ("ou" * 20) ],
  "ligne de 300" => [ ("la " * 100)[0, 300], ("a " * 150)[0, 300], ("e " * 150)[0, 300], ("ou " * 100)[0, 300] ],
  "y seuls" => [ "y y y y", "il y a", "y", "j'y", "y a-t-il" ],
  "h" => [ "h", "hh", "le héros hait la haute haie", "l'h", "ah oh eh hé" ],
  "200 lignes identiques" => [ "Les sanglots longs des violons de l'automne" ] * 200,
  "200 lignes la" => [ "la la la la la la la la" ] * 200,
  "40 x 300 la" => [ ("la " * 100)[0, 300] ] * 40,
  "40 x 300 a" => [ ("a " * 150)[0, 300] ] * 40,
  "40 x 300 rime" => [ ("amour toujours ")[0, 300] * 20 ].map { |l| l[0, 300] } * 40,
  "200 lignes distinctes" => Array.new(200) { |i| (LEX.rotate(i * 7).first(8).join(" "))[0, 60] },
  "une ligne puis vides" => [ "Demain, dès l'aube" ] + [ "" ] * 199,
  "mots soudés" => [ "anticonstitutionnellementvraiment " * 3 ] * 4,
  "anglais" => [ "The quick brown fox jumps over the lazy dog", "I love you so much my dear", "weekend football punch" ],
  "consonnes" => [ "bcdfg hjklm npqrs tvwxz", "pfff", "brrr", "chut", "tss", "mmm", "zzz" ],
  "ligatures" => [ "æ Æ œ Œ ÿ Ÿ", "cœur œil sœur œuf œufs bœufs", "Lætitia et cætera" ],
  "tréma" => [ "aiguë ambiguïté naïf Noël maïs haïr ouïe inouï" ],
  "crochets" => [ "[la nuit] (tombe) / toujours * ici", "*", "[]", "()", "//" ],
  "points de suspension" => [ "et puis… et puis...", "….", ". . ." ],
  "guillemets" => [ "« Viens », dit-elle, “ici” ‘là’ \"encore\"" ]
}

diriges.each do |nom, lignes|
  puts "dirigé : #{nom}"
  %w[auto classique contemporain].each do |mode|
    %w[reference none].each do |cal|
      essayer.call("dirigé : #{nom} (#{mode}, #{cal})", base.merge("lines" => lignes, "mode" => mode, "calibration" => cal))
    end
  end
  essayer.call("dirigé : #{nom} (parlé)", base.merge("lines" => lignes, "mode" => "contemporain", "registre" => "parle"))
  essayer.call("dirigé : #{nom} (poids nuls)",
               base.merge("lines" => lignes, "weights" => { "rimes" => 0, "echos" => 0, "insistances" => 0, "patterns_rythmiques" => 0 }))
end

# lectures imposées dirigées
vers = "Les sanglots longs des violons de l'automne"
[ "", "-", "---", "|||", "ˈˈˈ", "a", "le-sɑ̃-ɡlo", "le-sɑ̃-ɡlo-lɔ̃-de-vjɔ-lɔ̃-də-lo-tɔn", "ˈle|ˈsɑ̃|ˈɡlo", "le-sɑ̃-ɡlo |",
  "| le-sɑ̃", "le--sɑ̃", "le/sɑ̃/ɡlo", "x" * 600, ("a-" * 300)[0, 600], "̃̃̃", "ː", "'", "ˌ", "a|" * 100 ].each do |lue|
  %w[auto classique contemporain].each do |mode|
    essayer.call("lecture « #{lue[0, 20]} » (#{mode})",
                 base.merge("lines" => [ vers, "Blessent mon cœur", vers ], "mode" => mode, "transcriptions" => { vers => lue }))
  end
end

# ---- cas aléatoires ------------------------------------------------------------
cas_max.times { |k| puts "aléatoire #{k}" if (k % 200).zero?; essayer.call("aléatoire #{graine}/#{k}", params_alea) }

puts "graine #{graine} : #{faits} analyses menées au bout, refus #{refus.inspect}, trop longues #{trop_longs.size}"
puts "ERREURS : #{erreurs.size} sortes"
erreurs.each do |quoi, cas|
  puts "  #{cas.size} × #{quoi}"
  cas.first(2).each { |(etq, p)| puts "      #{etq} : #{p.to_json[0, 600]}" }
end
puts "Plus lents :"
durees.sort_by { |d| -d[0] }.first(15).each { |d, etq, n, c| puts format("  %7.3f s  %3d lignes %5d car.  %s", d, n, c, etq) }
File.write(ENV["SORTIE"], JSON.pretty_generate(erreurs.transform_values { |c| c.first(5) })) if ENV["SORTIE"]
exit(erreurs.empty? ? 0 : 1)
