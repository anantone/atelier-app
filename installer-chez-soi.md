# Installer l'atelier chez soi

Ce guide sert à faire tourner l'atelier sur votre propre ordinateur. Vos
poèmes n'en sortent pas : une fois l'installation faite, l'atelier marche même
sans connexion à Internet.

Il suffit de savoir copier une commande, la coller dans un terminal et appuyer
sur Entrée. Comptez quelques minutes d'attente (davantage si votre connexion
est lente) et environ 5 Go d'espace libre.


## 1. Installer Docker

Docker est un logiciel gratuit pour un usage personnel. Il fait tourner
l'atelier dans une boîte à part, sans rien installer d'autre sur votre
ordinateur. Si vous l'avez déjà, passez à l'étape 2.

### Windows

1. Ouvrez le menu Démarrer, tapez `PowerShell`, faites un clic droit sur
   « Windows PowerShell » et choisissez « Exécuter en tant
   qu'administrateur ». Collez cette commande, puis redémarrez l'ordinateur :

   ```powershell
   wsl --install
   ```

2. Téléchargez et installez
   [Docker Desktop pour Windows](https://docs.docker.com/desktop/setup/install/windows-install/)
   (pour la plupart des ordinateurs, la version « x86_64 »).
3. Ouvrez Docker Desktop et acceptez ses conditions. S'il propose de créer un
   compte, vous pouvez passer cette étape.

### Mac

1. Dans le menu Pomme, « À propos de ce Mac » indique votre puce : Apple (M1,
   M2…) ou Intel.
2. Téléchargez
   [Docker Desktop pour Mac](https://docs.docker.com/desktop/setup/install/mac-install/)
   dans la version qui correspond (« Apple silicon » ou « Intel chip »), ouvrez
   le fichier et glissez Docker dans Applications.
3. Ouvrez Docker et acceptez ses conditions. S'il propose de créer un compte,
   vous pouvez passer cette étape.

### Linux

Dans un terminal, collez ces commandes l'une après l'autre. Votre mot de passe
vous sera demandé ; rien ne s'affiche pendant que vous le tapez, c'est normal.

```sh
curl -fsSL https://get.docker.com -o get-docker.sh
```

```sh
sudo sh get-docker.sh
```

```sh
sudo usermod -aG docker $USER
```

Redémarrez ensuite l'ordinateur.


## 2. Installer l'atelier

Sous Windows et sur Mac, vérifiez d'abord que Docker Desktop est ouvert.

Ouvrez un terminal : « PowerShell » sous Windows (cette fois sans le mode
administrateur), « Terminal » sur Mac et sous Linux. Collez cette commande et
attendez qu'elle se termine ; beaucoup de texte défile, c'est normal :

```sh
docker build -t atelier https://codeberg.org/anantone/atelier-app.git
```

Puis celle-ci, qui démarre l'atelier :

```sh
docker run -d --name atelier -p 127.0.0.1:3030:80 -e SECRET_KEY_BASE_DUMMY=1 atelier
```

Attendez une dizaine de secondes et ouvrez cette adresse dans votre
navigateur : <http://localhost:3030>

C'est prêt. « localhost » désigne votre propre ordinateur, et l'atelier n'est
accessible que depuis lui.


## 3. Au quotidien

Pour arrêter l'atelier :

```sh
docker stop atelier
```

Pour le redémarrer, par exemple après avoir éteint l'ordinateur (sous Windows
et sur Mac, ouvrez d'abord Docker Desktop) :

```sh
docker start atelier
```

Puis retournez sur <http://localhost:3030>.


## Où sont mes poèmes ?

Dans votre navigateur, sur votre ordinateur, comme avec l'atelier en ligne.
Arrêter ou mettre à jour l'atelier ne les efface pas ; effacer les données du
navigateur, si. Pour les garder en lieu sûr, passez par le menu Exporter.

L'atelier en ligne et celui de votre ordinateur ne partagent rien. Pour
passer un poème de l'un à l'autre : Exporter, « Le travail complet », puis
Ouvrir dans l'autre.

Quand l'atelier dit que « le serveur » analyse vos poèmes, ce serveur est
ici votre ordinateur. La page Confidentialité, elle, décrit l'atelier en ligne.


## Mettre à jour

Collez ces trois commandes l'une après l'autre :

```sh
docker build -t atelier https://codeberg.org/anantone/atelier-app.git
```

```sh
docker rm -f atelier
```

```sh
docker run -d --name atelier -p 127.0.0.1:3030:80 -e SECRET_KEY_BASE_DUMMY=1 atelier
```


## Désinstaller

Exportez d'abord les poèmes que vous voulez garder, puis :

```sh
docker rm -f atelier
```

```sh
docker rmi atelier
```

Pour libérer aussi la place prise par les fichiers d'installation (si vous
utilisez Docker pour autre chose, cela vide aussi son cache) :

```sh
docker builder prune -f
```

Docker se désinstalle ensuite comme n'importe quel logiciel.


## Si quelque chose ne marche pas

- **« Cannot connect to the Docker daemon »**, ou un message qui parle de
  `docker` et de « pipe » : Docker n'est pas démarré. Ouvrez Docker Desktop,
  attendez une minute et recommencez.
- **« permission denied »** sous Linux : redémarrez l'ordinateur ; la dernière
  commande de l'étape 1 ne prend effet qu'après.
- **« The container name "/atelier" is already in use »** : l'atelier est déjà
  installé ; `docker start atelier` suffit.
- **« port is already allocated »** ou « address already in use » : un autre
  programme utilise le numéro 3030. Collez `docker rm -f atelier`, puis la
  commande `docker run` en remplaçant 3030 par 3031, et ouvrez
  <http://localhost:3031>. Gardez ensuite toujours le même numéro : le
  navigateur range vos poèmes par adresse.
- **La page ne s'affiche pas** : attendez encore quelques secondes et
  rechargez-la. L'adresse commence par `http://`, sans « s ».
