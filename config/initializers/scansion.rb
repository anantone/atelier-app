# Cache des scansions de lignes partagé entre les analyses d'un processus
# (Scansion::CacheLignes) : l'éditeur renvoie tout le poème à chaque
# modification, seule la ligne modifiée est alors rescandée. Créé avant le
# fork de Puma (pur Ruby, vide) : chaque worker remplit le sien.
# Depuis scansion 4.8, il garde aussi l'analyse accentuelle de chaque vers.
# Borné à ATELIER_CACHE_LIGNES entrées : lectures d'un vers (une par jeu
# d'options) et analyses, environ 3,6 par vers et 7 Ko chacune (mesuré le
# 2026-12-04 : 21 459 entrées pour 6 000 vers, +146 Mo de RSS). 50 000 :
# environ 14 000 vers, 350 Mo par worker au plus. (Avec scansion 4.7, sans
# les analyses : environ 4 entrées par vers, 9 Ko chacune, 450 Mo au plus.)
Scansion.cache_lignes = Scansion::CacheLignes.new(max: Integer(ENV.fetch("ATELIER_CACHE_LIGNES", "50000")))
