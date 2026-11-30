# Atelier

L'atelier d'écriture de [scansion] et [claudel] en application web : à mesure
qu'on tape un poème, l'éditeur montre les répétitions sonores et la structure
rythmique, et un panneau latéral donne les scores de densité phonétique ; on
essaie plusieurs versions d'un vers pour voir comment chacune change le score
du poème entier.

Le prototype local reste dans `poems/ruby/atelier` (référence des fonctions).
Le plan de travail est dans [docs/plan.md](docs/plan.md).

## Lancer en développement

Prérequis : Ruby 4, Node et Yarn, `espeak-ng` (bibliothèque partagée), et le
dépôt `poems` à côté de celui-ci (`../poems/ruby/gems/scansion` et
`../poems/ruby/gems/claudel`, tant que les gems ne sont pas publiées).

```sh
bin/setup        # gems, paquets JS, base SQLite
bin/dev          # http://localhost:3000 (serveur + esbuild en veille)
bin/rails test
```

## Organisation

```
app/services/analyseur.rb          scansion + claudel -> JSON (positions en caractères),
                                   une instance par processus, verrou autour d'espeak
app/services/requete_analyse.rb    vérification et nettoyage des paramètres, limites de taille
app/controllers/api/               POST /api/analyse, POST /api/variantes, GET /api/calibrations
app/controllers/editeur_controller.rb  la page de l'éditeur
app/javascript/editeur.js          éditeur CodeMirror 6, décorations, panneau latéral, réglages
config/initializers/content_security_policy.rb  CSP stricte (aucun script en ligne)
```

Sans compte, rien n'est stocké sur le serveur : le poème, ses versions, ses
lectures corrigées et les réglages restent dans le `localStorage` du
navigateur. Les comptes, les poèmes enregistrés, les calibrations
personnelles et les fonctions RGPD viennent aux étapes suivantes du plan.

## Crédits

La calibration classique est tirée du corpus Malherbə (Caen), sous licence
CC BY-NC-SA : l'application est à usage non commercial.

[scansion]: ../poems/ruby/gems/scansion
[claudel]: ../poems/ruby/gems/claudel
