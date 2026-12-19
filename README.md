# Atelier

L'atelier d'écriture de [scansion] et [claudel] en application web, en ligne
sur [atelier-poetique.org](https://atelier-poetique.org) : à mesure qu'on tape
un poème, l'éditeur montre les répétitions sonores et la structure rythmique,
et un panneau latéral donne les scores de densité phonétique ; on essaie
plusieurs versions d'un vers pour voir comment chacune change le score du
poème entier.

Pas de comptes : l'atelier est un outil de session. Le serveur analyse et
oublie ; le poème, ses versions, ses lectures corrigées, les réglages et les
calibrations importées restent dans le `localStorage` du navigateur. Le menu
Exporter en fait des fichiers : le travail complet (`.atelier.json`, que
Ouvrir sait reprendre), un rapport d'analyse, le poème seul.


## Lancer en développement

Prérequis : Ruby 4.0 (`.ruby-version`), Node et Yarn, et la bibliothèque
d'espeak-ng (`apt install espeak-ng libespeak-ng-dev` ; `brew install
espeak-ng` sur macOS).

```sh
bin/setup        # gems, paquets JS, base SQLite
bin/dev          # http://localhost:3000 (serveur + esbuild en veille)
bin/rails test
bin/ci           # tout : rubocop, audits des gems et des paquets JS, brakeman, tests
```

Les gems [scansion] et [claudel] viennent de rubygems.org (`Gemfile`,
`Gemfile.lock` : ce que prennent l'image Docker et la production). Avec
leurs copies de travail à côté (`../gems/scansion`, `../gems/claudel`),
`bin/rails` et `bin/dev` chargent celles-ci à la place (`Gemfile.local`,
choisi par `config/boot.rb`). `bundle exec …` garde les versions publiées.


## Organisation

```
app/services/analyseur.rb          scansion + claudel -> JSON (positions en caractères) ; une
                                   instance par processus, une analyse à la fois, durée bornée,
                                   cache des dernières analyses
app/services/requete_analyse.rb    vérification des paramètres : caractères permis, tailles
app/services/calibration_importee.rb  vérification d'une calibration importée (claudel --calibrer)
app/services/budget_analyse.rb     temps d'analyse consommé par adresse (limite de débit)
app/services/prechauffage.rb       à l'arrivée d'un worker Puma : exemples analysés, code chaud
app/services/exemples.rb           poèmes du menu Exemples (config/exemples.yml)
app/controllers/api/               POST /api/analyse, /api/apport, /api/variantes,
                                   /api/calibrations/verifier ; GET /api/calibrations, /api/exemples
app/javascript/editeur.js          éditeur CodeMirror 6, marques, panneau latéral, réglages
app/javascript/markdown.js         ouverture d'un poème en Markdown (.md), sans ses marques
app/javascript/travail.js          export et reprise du travail (.json), rapport d'analyse (.txt)
app/views/pages/                   À propos, Confidentialité (mentions : config/atelier.yml)
config/initializers/content_security_policy.rb  CSP stricte (aucun script en ligne)
config/initializers/session_store.rb  sessions désactivées : aucun cookie
config/initializers/journaux.rb    adresse IP tronquée dans les journaux
config/initializers/scansion.rb    cache des vers déjà lus, partagé entre les analyses
```

Une calibration personnelle se fait hors de l'atelier avec `claudel
--calibrer` et s'importe dans les Réglages : fichier JSON vérifié par le
serveur, renvoyé sous forme compacte avec chaque analyse, jamais gardé.


## Réglages du serveur

Variables d'environnement, toutes facultatives :

| Variable | Défaut | Rôle |
|---|---|---|
| `WEB_CONCURRENCY` | 1 | workers Puma : un par cœur (une analyse à la fois par worker) |
| `ATELIER_DUREE_MAX_ANALYSE` | 4 | secondes permises à une analyse (au-delà : 503) |
| `ATELIER_BUDGET_MINUTE_MS`, `ATELIER_BUDGET_HEURE_MS` | 30 000, 600 000 | temps d'analyse permis par adresse, par minute et par heure |
| `ATELIER_CACHE_ANALYSES` | 16 | dernières analyses gardées par worker |
| `ATELIER_CACHE_LIGNES` | 50 000 | vers lus gardés par worker (scansion) |

Limites d'une demande (`RequeteAnalyse`) : 200 vers, 300 caractères par
vers, 12 000 en tout, 20 versions d'un vers.

Déploiement : Kamal (`config/deploy.yml`), image Docker (`Dockerfile`, avec
`libespeak-ng1` et `espeak-ng-data`).


## Licence et crédits

Copyright (C) 2026 anantone.

Le code de l'atelier est un logiciel libre, sous licence GNU Affero General
Public License, version 3 ou toute version ultérieure : voir
[LICENSE](LICENSE). Il est distribué sans aucune garantie.

La calibration classique est tirée du corpus Malherbə (CRISCO, université de
Caen), sous licence CC BY-NC-SA : l'application est à usage non commercial.

[scansion]: https://rubygems.org/gems/scansion
[claudel]: https://rubygems.org/gems/claudel
