# Atelier en ligne — plan

> Plan et décisions du 2026-11-30, gardés comme trace ; l'atelier est en ligne
> depuis. Relu le 2026-12-23 : ce qui a changé est signalé sur place. L'état
> actuel est dans le [README](../README.md) et dans le code.

Faire du prototype `poems/ruby/atelier` (WEBrick local) une application web
publique, sûre et conforme au RGPD. Le prototype reste intact : c'est la
référence des fonctions.

**Décision du 2026-11-30 : pas de comptes.** L'atelier reste un outil qu'on
utilise le temps d'une session de travail, dont on exporte ses résultats. Le
serveur analyse sans rien enregistrer (depuis, un cache en mémoire vive
garde un temps les dernières analyses) : il ne garde ni poème, ni
calibration, ni identité. Le RGPD s'en trouve réduit à l'essentiel (journaux, compteurs de
débit, page de confidentialité).

## Cadre décidé

- **Hébergement** : VPS personnel dans l'UE. Usage non commercial (condition
  de la licence CC BY-NC-SA du corpus Malherbə, crédité sur une page
  « À propos »).
- **Pile** : Rails 8 (Puma, SQLite, Solid Cache, Propshaft ; Solid Queue et
  Cable retirés à l'étape 6),
  JavaScript construit par esbuild (`jsbundling-rails`) : l'éditeur
  CodeMirror 6 du prototype est repris presque tel quel. Pas de Turbo ni de
  Stimulus : l'éditeur est une seule page JavaScript. Depuis le 2026-12-05,
  Turbo est chargé sur toutes les pages pour une application Android
  (Hotwire Native), qui en a besoin, mais coupé dans l'éditeur ; pas de
  Stimulus.
- **Gems** : `scansion` et `claudel` (versions : `Gemfile`), publiées sur
  rubygems.org (depuis le 2026-11-30 ; auparavant par chemin vers
  `../poems/ruby/gems/…`).
- **Tout dans le navigateur** : le poème, ses versions, ses lectures
  corrigées, les réglages et les calibrations importées restent dans le
  `localStorage`. Pour garder ou transmettre son travail : l'exporter.
- **Calibrations personnelles** : faites hors de l'atelier avec claudel
  (`claudel --calibrer`), importées comme fichier JSON ; pas de calcul de
  corpus sur le serveur.
- **Nommage** : identifiants, commentaires et textes en français (ASCII) ;
  noms imposés par Rails et Ruby en anglais. Les clés JSON de l'analyse
  restent celles du prototype dans un premier temps (`lines`, `verses`…),
  pour reprendre `main.js` sans réécriture.

## Étapes

### 1. Squelette et éditeur anonyme — fait (2026-11-30)

- `rails new` (esbuild, sans Turbo/Stimulus/Action Text/Mailbox/Storage).
- `Analyseur` du prototype porté en objet de service
  (`app/services/analyseur.rb`), sans bibliothèque de poèmes ni calibrations
  sur disque : seulement les trois calibrations de claudel (contemporain,
  moderne, classique).
- Contrôleurs JSON : `POST /api/analyse`, `POST /api/variantes`,
  `GET /api/calibrations`. Page unique `/` (éditeur, Réglages ; plus de
  page Corpus).
- `main.js`, `style.css` et le HTML repris ; boutons Enregistrer / Ouvrir
  remplacés par « gardé dans ce navigateur », Ouvrir un `.txt` et
  Télécharger.
- Premières protections, peu coûteuses : limites de taille, `rate_limit`,
  CSP, nettoyage des entrées (voir § Sécurité).

### 2. Durcissement de l'analyse — fait (2026-11-30)

Mesures (machine de développement, un thread) : un poème réel de 200 vers
≈ 1,5 s. Des entrées permises mais absurdes coûtent bien plus : 300 voyelles
d'affilée ≈ 1,8 s pour un seul vers ; 40 vers de « aaaa… » ou de
« l'l'l'… » 8 à 12 s, car la recherche de répétitions croît comme le carré
du nombre d'occurrences d'un même son. Une analyse tient le verrou d'espeak
et bloque son worker pendant ce temps.

- **Mots bornés** : 40 caractères au plus (lettres liées par apostrophes et
  traits d'union) ; aucun mot français n'approche.
- **Durée bornée** : 4 s par analyse sous le verrou (8 s pour un essai de
  versions), `ATELIER_DUREE_MAX_ANALYSE` ; au-delà, `503`. `Timeout` suffit :
  il n'interrompt pas un appel C, mais espeak ne traite qu'un petit morceau
  par appel ; les caches de scansion, claudel et phonemizer_ffi s'écrivent
  en une affectation et les verrous se libèrent par `ensure`. Testé :
  interruption à 4,1 s, analyses suivantes identiques. Pas besoin de
  sous-processus.
- **Budget de temps** (`BudgetAnalyse`) : en plus du nombre de demandes,
  le temps passé à analyser (sous le verrou, attente exclue) par IP : 30 s
  par minute, 10 min par heure (`ATELIER_BUDGET_MINUTE_MS`,
  `ATELIER_BUDGET_HEURE_MS`) ; au-delà, `429`.
- **Workers** : `WEB_CONCURRENCY` workers (un par cœur), 3 threads chacun.
  phonemizer_ffi initialise espeak au premier appel et `Analyseur.instance`
  est créé à la demande : rien n'est initialisé avant le fork ; chaque
  worker chauffe l'analyseur dans `before_worker_boot`. Testé : 48
  demandes simultanées, en un processus et en 2 workers, toutes identiques
  aux résultats une à une.
- **Tests** : entrées permises absurdes (ponctuation seule, consonnes,
  voyelles, apostrophes, traits d'union, majuscules, chiffres romains,
  lectures corrigées absurdes), interruption, concurrence entre threads,
  budget.

### 3. Calibrations importées — fait (2026-11-30)

- Réglages → calibration : « Importer une calibration… » (fichier `.json`
  écrit par `claudel --calibrer`), avec un lien vers la section « Calibrer
  sur son propre corpus » du README de claudel. On la nomme ; elle s'ajoute
  aux trois de référence, dans ce navigateur seulement ; on peut la
  supprimer.
- `POST /api/calibrations/verifier` lit le fichier et répond par une forme
  compacte (`stats`, `n`, `centiles_score`, `classes`) ou par une erreur
  claire : fichier trop gros (64 Ko au plus, centiles compris), JSON mal formé, critère manquant ou inconnu, nombre non
  fini, écart-type nul ou négatif, `n` hors bornes, et **réglages de
  calibration différents de ceux de l'atelier** (`Calibration#correspond?`) :
  les scores ne seraient pas comparables.
- Chaque analyse avec une calibration importée envoie cette forme compacte
  (5 à 15 Ko avec les centiles) ; le serveur la revérifie à chaque fois
  (bornes, nombres finis, écart-type > 0) et ne la garde pas. Le nom donné
  par l'utilisateur ne quitte pas le navigateur.
- Limite connue : `claudel --calibrer` lit des fichiers texte, sans les
  lectures corrigées à la main.

### 4. Exporter et reprendre son travail, exemples — fait (2026-11-30)

- Menu **Exporter** : le travail complet (`.atelier.json` : titre, texte,
  lectures corrigées des vers présents, versions de chaque vers, réglages,
  calibration importée choisie avec son nom), le rapport d'analyse (`.txt` :
  cadre, score, critères, vers par vers en API avec accents et groupes,
  répétitions et rimes principales, lectures corrigées), le poème seul
  (`.txt`). Rien ne passe par le serveur.
- **Ouvrir…** reprend un `.txt` ou un `.atelier.json` ; le fichier est
  vérifié dans le navigateur (`app/javascript/travail.js` : format, version,
  types, tailles, valeurs permises) puis l'analyse revérifie tout. Une
  calibration importée du fichier s'ajoute à ce navigateur s'il ne l'a pas.
- Menu **Exemples** : poèmes de `config/exemples.yml` (titre, auteur,
  source, texte, régime facultatif), servis par `GET /api/exemples` ; un
  test vérifie que chacun passe les contrôles d'une analyse. Deux poèmes du
  domaine public pour commencer (Baudelaire, Verlaine) ; d'autres ajoutés depuis.

### 5. Confidentialité (RGPD) — fait (2026-11-30)

- **Aucun cookie** : sessions désactivées (`config/initializers/session_store.rb`).
  Le jeton CSRF de Rails n'avait plus rien à protéger (aucune demande ne
  porte d'identité) ; à sa place, `ApplicationController#verifier_origine`
  refuse toute demande non-GET venue d'un autre site (`Sec-Fetch-Site`
  différent de `same-origin`, ou `Origin` étrangère), et l'API exige un
  corps `application/json` (`415` sinon).
- **IP** : les compteurs de débit n'en gardent qu'une empreinte (HMAC avec
  `secret_key_base`), dans un cache dont rien ne reste plus d'un jour
  (`config/cache.yml`, `max_age`). Les journaux Rails portent l'IP tronquée
  (/24, /48 ; `config/initializers/journaux.rb`) ; le texte des poèmes et
  des calibrations y est masqué.
- Pages **À propos** (scansion, claudel, eSpeak NG, sources des
  calibrations, crédit Malherbə CC BY-NC-SA) et **Confidentialité** (ce que
  reçoit le serveur, ce qui reste dans le navigateur, IP, aucun cookie ni
  tiers, hébergement, responsable, droits, CNIL). Les mentions propres à
  l'exploitant viennent de `config/atelier.yml` (responsable, contact,
  hébergeur, durée des journaux), remplies depuis ;
  la page affiche « à compléter » tant qu'elles manquent.

### 6. Mise en ligne

Fait (2026-11-30) :

- Ruby 4.0.10 (CVE-2026-132825 sur 4.0.1, signalée par Brakeman) :
  `.ruby-version`, `Dockerfile`.
- `Dockerfile` : `libespeak-ng1` et `espeak-ng-data` dans l'image.
- Solid Queue et Solid Cable retirés (ni tâches de fond ni websockets) ;
  Action Cable n'est plus chargé ; Solid Cache reste pour les compteurs de
  débit.
- `config/deploy.yml` : `WEB_CONCURRENCY` (un worker par cœur),
  `LOG_REQUESTS: false` (Thruster ne journalise plus les requêtes).
- Page Confidentialité : le proxy (kamal-proxy) journalise chaque requête
  avec l'IP complète, sans option documentée pour l'éviter ; la page le dit.

- `config/deploy.yml` : VPS `63.250.54.125` (SSDNodes, Amsterdam, 2 vCPU,
  8 Go), domaine `atelier-poetique.org` (HTTPS par Let's Encrypt), registre
  local (`localhost:5555`, image poussée par SSH), utilisateur SSH `root`.
  Journaux de l'application et de kamal-proxy par journald, sans `max-size`
  (`logging.driver`, `proxy.run.options`, `proxy.run.log_max_size: ""`) ;
  `bin/kamal config` valide le fichier.

Restait à faire avant la mise en ligne (liste du 2026-11-30, gardée telle
quelle) :

- **DNS** : le domaine est chez Cloudflare, en mode proxy (nuage orange :
  les enregistrements A/AAAA pointent vers Cloudflare). À passer en
  **« DNS only »** (nuage gris), A → `63.250.54.125`, AAAA retiré ou vers
  l'IPv6 du VPS ; de même pour `www` s'il doit servir. Sinon : Cloudflare
  déchiffre tout le trafic (poèmes compris), hors UE, contre ce que dit la
  page Confidentialité ; toutes les demandes arrivent avec une IP de
  Cloudflare (débit partagé entre tous) ; et Let's Encrypt ne joint pas
  kamal-proxy.
- **Serveur** : accès SSH par clé pour `root` ; Docker installé par
  `bin/kamal setup`. Durée des journaux : dans
  `/etc/systemd/journald.conf`, `Storage=persistent` et
  `MaxRetentionSec=28day`, puis `systemctl restart systemd-journald`
  (conformément à `duree_journaux` de `config/atelier.yml`).
- **Commiter** : Kamal construit l'image à partir du dernier commit, pas
  des fichiers de travail.
- `bin/kamal setup`, puis vérifier en ligne : `/up`, une analyse, le 403
  d'une demande venue d'ailleurs, `bin/kamal proxy logs` (ce que le proxy
  journalise vraiment), `journalctl` (durée).
- Base SQLite réduite au cache (compteurs de débit) : rien à sauvegarder.

## Sécurité, dès l'étape 1

- **Taille** : au plus 200 vers (borne haute du corpus classique), 300
  caractères par vers, 12 000 caractères au total, 20 versions candidates
  par appel, et un budget versions × caractères du poème (60 000) ; corps
  JSON de 256 Ko au plus ; `413` au-delà, `422` pour une demande mal formée.
- **Entrées** : liste blanche de caractères. Un vers ne contient que les
  lettres du français (accents compris, forme composée NFC : l'éditeur
  normalise ce qu'on colle), des chiffres (depuis le 2026-12-03 : scansion
  les lit en lettres), des espaces (insécables comprises) et la
  ponctuation courante ; une lecture corrigée, que l'API du français et ses
  séparateurs. Tout autre caractère (emoji, autre alphabet, caractère de
  contrôle ou invisible) est refusé
  (`422`) avec un message qui nomme la ligne et le caractère. Paramètres sur
  liste blanche (`mode`, `registre`, `calibration`, poids bornés à 0–3).
- **Débit** : `rate_limit` et budget de temps par IP sur les endpoints
  d'analyse ; cache Solid Cache en production.
- **CSP** : `default-src 'self'`, `script-src 'self'` (aucun script en
  ligne), `style-src-elem 'self'` + nonce (feuilles injectées par
  CodeMirror, `#hot-style`), `style-src-attr 'unsafe-inline'` (couleurs
  posées en attribut `style` par les décorations ; sans risque d'exécution),
  `object-src 'none'`, `frame-ancestors 'none'`, `base-uri 'self'`,
  `form-action 'self'`.
- **HTML injecté** : revue des 19 `innerHTML` de `main.js` ; tout texte venu
  du poème, de l'utilisateur ou du serveur passe par `esc()` (y compris les
  attributs `value`, `title`, `data-*`), ou est posé par `textContent`.
- **Autres sites** : pas de cookie ni de jeton CSRF ; demandes non-GET
  d'une autre origine refusées (`403`), corps JSON exigé (`415`).
- **Calibrations importées** : vérifiées à l'import et revérifiées à
  chaque analyse ; jamais écrites sur le serveur.
- **HTTPS** : `force_ssl` (redirection et HSTS, sauf `/up`) et
  `assume_ssl` (TLS terminé par le proxy) en production.
