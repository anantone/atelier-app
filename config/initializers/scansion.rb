# Cache des scansions de lignes partagé entre les analyses d'un processus
# (Scansion::CacheLignes, scansion ≥ 4.6) : l'éditeur renvoie tout le poème à
# chaque modification, seule la ligne modifiée est alors rescandée. Créé
# avant le fork de Puma (pur Ruby, vide) : chaque worker remplit le sien.
# Borné à ATELIER_CACHE_LIGNES entrées : une par ligne et jeu d'options,
# environ 4 par vers, environ 9 Ko chacune (mesuré le 2026-12-03 : 46 577
# entrées pour 10 000 vers, +410 Mo de RSS, cache des transcriptions
# d'espeak compris). 50 000 : environ 12 000 vers,
# 450 Mo par worker au plus.
if Scansion.respond_to?(:cache_lignes=)
  Scansion.cache_lignes = Scansion::CacheLignes.new(max: Integer(ENV.fetch("ATELIER_CACHE_LIGNES", "50000")))
end
