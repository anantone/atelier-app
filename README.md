# Atelier

L'atelier d'écriture de [scansion] et [claudel] en application web : à mesure
qu'on tape un poème, l'éditeur montre les répétitions sonores et la structure
rythmique, et un panneau latéral donne les scores de densité phonétique ; on
essaie plusieurs versions d'un vers pour voir comment chacune change le score
du poème entier.


## Lancer en développement

Prérequis : Ruby 4, Node et Yarn, et `espeak-ng` avec sa bibliothèque
partagée (`apt install espeak-ng libespeak-ng-dev` ; `brew install espeak-ng`
sur macOS). Les gems [scansion] (4.0) et [claudel] (0.2) viennent de
rubygems.org avec le reste (`bundle install`).

```sh
bin/setup        # gems, paquets JS, base SQLite
bin/dev          # http://localhost:3000 (serveur + esbuild en veille)
bin/rails test
```

## Organisation

```
app/services/analyseur.rb          scansion + claudel -> JSON (positions en caractères),
                                   une instance par processus, verrou autour d'espeak
app/services/requete_analyse.rb    vérification des paramètres : caractères permis, limites de taille
app/services/calibration_importee.rb  vérification d'une calibration importée (claudel --calibrer)
app/services/budget_analyse.rb     temps d'analyse consommé par IP (limite de débit)
app/controllers/api/               POST /api/analyse, POST /api/variantes, GET /api/calibrations,
                                   POST /api/calibrations/verifier
app/controllers/editeur_controller.rb  la page de l'éditeur
app/javascript/editeur.js          éditeur CodeMirror 6, décorations, panneau latéral, réglages
app/javascript/travail.js          export et reprise du travail (.json), rapport d'analyse (.txt)
config/exemples.yml                poèmes du menu Exemples (GET /api/exemples)
config/atelier.yml                 mentions de la page Confidentialité (à remplir avant la mise en ligne)
app/views/pages/                   À propos, Confidentialité
config/initializers/content_security_policy.rb  CSP stricte (aucun script en ligne)
config/initializers/session_store.rb  sessions désactivées : aucun cookie
config/initializers/journaux.rb    IP tronquée dans les journaux
```

Pas de comptes : l'atelier est un outil de session. Le serveur analyse et
oublie ; le poème, ses versions, ses lectures corrigées, les réglages et les
calibrations importées restent dans le `localStorage` du navigateur. Une
calibration personnelle se fait hors de l'atelier avec `claudel --calibrer`
et s'importe dans les Réglages (fichier JSON vérifié par le serveur, renvoyé
sous forme compacte avec chaque analyse, jamais gardé). Menu Exporter : le
travail complet (`.atelier.json`, que Ouvrir sait reprendre), un rapport
d'analyse, le poème seul.

## Crédits

La calibration classique est tirée du corpus Malherbə (Caen), sous licence
CC BY-NC-SA : l'application est à usage non commercial.

[scansion]: https://rubygems.org/gems/scansion
[claudel]: https://rubygems.org/gems/claudel
