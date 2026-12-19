// yarn test
import test from 'node:test'
import assert from 'node:assert/strict'
import { lireMarkdown } from '../../app/javascript/markdown.js'

const lit = (contenu, texte, titre = '') => assert.deepEqual(lireMarkdown(contenu), { texte, titre })

test('le premier en-tête est le titre, les suivants restent sans #', () => {
  lit('# Nuit *blanche*\n\nUn vers,\nun autre.\n\n## II\n\nLa suite\n', 'Un vers,\nun autre.\n\nII\n\nLa suite', 'Nuit blanche')
  lit('Nuit blanche\n============\n\nUn vers\n', 'Un vers', 'Nuit blanche')
  lit('Un vers\n\n# Partie\n\nUn autre\n', 'Un vers\n\nPartie\n\nUn autre')
})

test('en-tête YAML : son titre seulement, pas répété', () => {
  lit('---\ntitle: "L\'été"\ntags:\n  - a\n- b\ndate: 2022-01-13\n---\n# L\'été\n\nUn vers\n', 'Un vers', 'L\'été')
  lit('---\n\nUn vers\n\n---\n\nUn autre\n', 'Un vers\n\nUn autre') // deux filets, pas un en-tête
})

test('italiques, gras, liens, images, code, HTML', () => {
  lit('Un *vers* **très** ***fort***, _penché_ et __gras__\n', 'Un vers très fort, penché et gras')
  lit('*Un italique\nsur deux vers*\n', 'Un italique\nsur deux vers')
  lit('Voir [la mer](https://exemple.fr/a_b) ![vue](x.png)`ici` ~~non~~[^1]\n\n[^1]: une note\n', 'Voir la mer ici non')
  lit('Un vers<br>\nun <em>autre</em><!-- à\nrevoir -->\n', 'Un vers\nun autre')
})

test('fins de vers, citations, filets, lignes vides', () => {
  lit('Un vers  \nun autre\\\nle dernier\n', 'Un vers\nun autre\nle dernier')
  lit('> Un vers\n> un autre\n>\n> le dernier\n', 'Un vers\nun autre\n\nle dernier')
  lit('Un\n\n* * *\n\nDeux\n\n\n\nTrois\n', 'Un\n\nDeux\n\nTrois')
  lit('\uFEFFUn vers\r\nun autre\r\n', 'Un vers\nun autre')
})

test('un fichier tordu ne bloque pas', () => {
  const debut = Date.now()
  for (const l of [' \n', ' #\n', '- a: b\n', '*', '_a', '[', '> ', '`']) lireMarkdown('---\n' + l.repeat(5000))
  assert.ok(Date.now() - debut < 2000)
})

test('ce qui appartient au poème reste', () => {
  lit('- Où vas-tu ?\n— Là-bas.\n1. Premier\n[sic] (bis) 3 * 4\n', '- Où vas-tu ?\n— Là-bas.\n1. Premier\n[sic] (bis) 3 * 4')
  lit('Une étoile \\* et un \\#mot\n\\- tiret\n#mot sans espace\n', 'Une étoile * et un #mot\n- tiret\n#mot sans espace')
  lit('deux&nbsp;points &amp; cie &inconnu;\n', 'deux\u00A0points & cie &inconnu;')
  lit('', '')
})
