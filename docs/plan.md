# Atelier en ligne — plan

Faire du prototype `poems/ruby/atelier` (WEBrick local) une application web
publique, sûre, avec comptes et conforme au RGPD. Le prototype reste intact :
c'est la référence des fonctions.

## Cadre décidé

- **Hébergement** : VPS personnel dans l'UE. Usage non commercial (condition
  de la licence CC BY-NC-SA du corpus Malherbə, crédité sur une page
  « À propos »).
- **Pile** : Rails 8 (Puma, SQLite, Solid Queue / Cache / Cable, Propshaft),
  JavaScript construit par esbuild (`jsbundling-rails`) : l'éditeur
  CodeMirror 6 du prototype est repris presque tel quel. Pas de Turbo ni de
  Stimulus : l'éditeur est une seule page JavaScript.
- **Gems** : `scansion` et `claudel` par chemin (`../poems/ruby/gems/…`)
  jusqu'à leur publication sur rubygems.
- **Sans compte** : tout marche ; le poème, ses versions, ses lectures
  corrigées et les réglages restent dans le `localStorage` du navigateur. Le
  serveur analyse et oublie : il ne stocke rien d'un visiteur anonyme.
- **Avec compte** : poèmes (texte + lectures corrigées par vers) gardés sans
  limite de durée dans le compte ; calibrations personnelles (page Corpus).
- **Nommage** : identifiants, commentaires et textes en français (ASCII) ;
  noms imposés par Rails et Ruby en anglais. Les clés JSON de l'analyse
  restent celles du prototype dans un premier temps (`lines`, `verses`…),
  pour reprendre `main.js` sans réécriture.

## Étapes

### 1. Squelette et éditeur anonyme (cette session)

- `rails new` (esbuild, sans Turbo/Stimulus/Action Text/Mailbox/Storage).
- `Analyseur` du prototype porté en objet de service
  (`app/services/analyseur.rb`), sans bibliothèque de poèmes ni calibrations
  sur disque : seulement les trois calibrations de claudel (contemporain,
  moderne, classique).
- Contrôleurs JSON : `POST /api/analyse`, `POST /api/variantes`,
  `GET /api/calibrations`. Page unique `/` (éditeur, Réglages, Corpus
  masqué tant qu'il n'y a pas de compte).
- `main.js`, `style.css` et le HTML repris ; boutons Enregistrer / Ouvrir
  remplacés, pour l'anonyme, par « garder dans ce navigateur » et
  Télécharger.
- Premières protections, peu coûteuses : limites de taille, `rate_limit`,
  CSP, nettoyage des entrées (voir § Sécurité).

### 2. Durcissement de l'analyse

Mesures du 2026-11-30 (machine de développement, un thread) : 200 vers de
60 caractères ≈ 1,5 s ; 200 vers de 100 caractères ≈ 2,4 s ; 20 versions sur
ce dernier poème : 36 s sans budget (d'où le budget versions × caractères,
5,6 s au pire avec lui). Une analyse longue tient le verrou d'espeak et
bloque le worker : la limite de débit par nombre de demandes ne suffit pas.

- Limite de débit au coût (caractères analysés par minute et par IP /
  utilisateur), en plus du nombre de demandes.
- Décalage des positions pour les caractères hors du plan de base (emoji,
  𝔄) : Ruby compte des points de code, JavaScript des unités UTF-16.

- Tests d'entrées hostiles contre espeak-ng : vers très longs, Unicode
  bizarre (combinants, RTL, emoji, zéro-largeur, surrogates invalides),
  caractères de contrôle, octets nuls, UTF-8 invalide.
- Mesure du pire temps d'analyse aux limites choisies ; ajustement des
  limites.
- Concurrence : le mutex de l'analyseur sérialise espeak dans un processus ;
  les caches (calibrations chargées) sont figés au démarrage. Puma en
  plusieurs workers (processus) pour analyser en parallèle, quelques threads
  par worker.
- Si une entrée peut bloquer espeak malgré les limites : analyse dans un
  sous-processus qu'on peut tuer (un `Timeout` Ruby n'interrompt pas un
  appel C par FFI).

### 3. Comptes

- Générateur d'authentification de Rails 8 (bcrypt, `Session`, réinitialisation
  du mot de passe par courriel), plus l'inscription.
- Confirmation de l'adresse courriel avant usage du compte ; envoi par un
  SMTP situé dans l'UE.
- `rate_limit` sur connexion, inscription et réinitialisation.
- `Session` sans adresse IP ni user-agent (ou effacés vite) : minimisation.

### 4. Poèmes enregistrés

- Modèle `Poeme` (utilisateur, titre, texte, transcriptions JSON,
  horodatage). Toute requête passe par `Current.user.poemes` : jamais de
  `Poeme.find` nu.
- Boutons Nouveau / Ouvrir / Enregistrer du prototype pour un utilisateur
  connecté ; import d'un poème gardé dans le navigateur vers le compte.
- Limites : nombre de poèmes par compte, taille d'un poème.

### 5. Corpus et calibrations personnelles

- Modèle `Calibration` (utilisateur, nom, régime, registre, poèmes retenus,
  données de claudel en JSON, état : en attente / prête / échec).
- Calcul dans un job Solid Queue (`CalibrationJob`), un seul à la fois par
  utilisateur ; quota de calibrations et de poèmes par calibration ; la page
  Corpus suit l'état du job.
- Les calibrations personnelles s'ajoutent aux trois de référence, pour leur
  seul propriétaire.

### 6. RGPD

- Page « Confidentialité » : responsable, données traitées (adresse
  courriel, mot de passe chiffré, poèmes, calibrations), finalité, base
  légale (contrat), durées, droits, hébergeur UE, contact.
- Aucun traceur, aucune ressource tierce (polices et scripts servis par
  l'application) : seul le cookie de session, strictement nécessaire, donc
  pas de bandeau de consentement.
- Export de toutes ses données (JSON) depuis le compte.
- Suppression du compte et de toutes ses données, immédiate.
- Journaux : paramètres filtrés (`lines`, `texte`, `transcriptions`,
  `candidates`, mots de passe), IP tronquées ou non journalisées, rotation
  courte.

### 7. Mise en ligne

- Déploiement sur le VPS (Kamal ou systemd + Caddy/Thruster, HTTPS),
  `espeak-ng` installé sur l'hôte ou dans l'image.
- Sauvegardes chiffrées de la base SQLite.
- Page « À propos » : scansion, claudel, sources des calibrations, crédit
  Malherbə (CC BY-NC-SA).

## Sécurité, dès l'étape 1

- **Taille** : au plus 200 vers (borne haute du corpus classique), 300
  caractères par vers, 12 000 caractères au total, 20 versions candidates
  par appel, et un budget versions × caractères du poème (60 000) ; corps
  JSON de 256 Ko au plus ; `413` au-delà, `422` pour une demande mal formée.
- **Entrées** : UTF-8 invalide nettoyé, caractères de contrôle, de format
  (zéro-largeur, marques de direction), d'usage privé et non attribués
  remplacés par une espace (pas supprimés : les positions renvoyées doivent
  rester celles du texte de l'éditeur ; pas de normalisation NFC pour la
  même raison), paramètres sur liste blanche (`mode`, `registre`,
  `calibration`, poids bornés à 0–3).
- **Débit** : `rate_limit` par IP (anonyme) et par utilisateur (connecté)
  sur les endpoints d'analyse ; cache Solid Cache en production.
- **CSP** : `default-src 'self'`, `script-src 'self'` (aucun script en
  ligne), `style-src-elem 'self'` + nonce (feuilles injectées par
  CodeMirror, `#hot-style`), `style-src-attr 'unsafe-inline'` (couleurs
  posées en attribut `style` par les décorations ; sans risque d'exécution),
  `object-src 'none'`, `frame-ancestors 'none'`, `base-uri 'self'`,
  `form-action 'self'`.
- **HTML injecté** : revue des 19 `innerHTML` de `main.js` ; tout texte venu
  du poème, de l'utilisateur ou du serveur passe par `esc()` (y compris les
  attributs `value`, `title`, `data-*`), ou est posé par `textContent`.
- **CSRF** : jeton Rails envoyé en en-tête `X-CSRF-Token` par `fetch`.
- **Cookies** : `secure`, `httponly`, `SameSite=Lax` ; `force_ssl` en
  production.
- **Portée** : toute donnée par utilisateur passe par `Current.user`
  (poèmes, calibrations), avec des tests qui vérifient qu'un autre compte
  obtient un 404.
