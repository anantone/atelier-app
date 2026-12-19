// Un poème écrit en Markdown (.md), ouvert dans l'éditeur : le texte sans ses
// marques, qui ne sont pas dans les vers, et son titre s'il en a un.
//
// Fonction pure, du texte au texte : rien n'est rendu en HTML. Ce qu'un poème
// emploie pour lui-même reste : tiret de dialogue en début de vers, numéros,
// retraits mis à part, crochets et parenthèses, astérisque entre deux espaces.

// caractères protégés par une barre oblique (\*, \_, \#…), mis à l'abri dans
// la zone privée d'Unicode pendant qu'on ôte les marques
const ECHAPPES = '\\`*_{}[]()#+-.!>~|"\''
const ABRI = 0xE000
const abriter = (t) => t.replace(/\\([\\`*_{}[\]()#+\-.!>~|"'])/g, (_, c) => String.fromCharCode(ABRI + ECHAPPES.indexOf(c)))
const rendre = (t) => t.replace(/[\uE000-\uE0FF]/g, c => ECHAPPES[c.charCodeAt(0) - ABRI] ?? '')

const ENTITES = { nbsp: '\u00A0', amp: '&', lt: '<', gt: '>', quot: '"', laquo: '«', raquo: '»', hellip: '…', mdash: '—', ndash: '–', rsquo: '’' }

function sansMarques (ligne) {
  return ligne
    .replace(/!\[[^\]]*\]\([^)]*\)/g, '') // image
    .replace(/\[\^[^\]]+\]/g, '') // appel de note
    .replace(/\[([^\]]*)\]\([^)]*\)/g, '$1') // lien : son texte
    .replace(/<\/?[a-z][^>]*>/gi, '')
    .replace(/(`+)(.*?)\1/g, '$2')
    .replace(/~~(.*?)~~/g, '$1')
    // *italique*, **gras** : marques collées à un mot, même si elles ne se
    // referment qu'au vers suivant ; « _ » seulement au bord d'un mot
    .replace(/\*+(?=\S)|(?<=\S)\*+/g, '')
    .replace(/(?<![\p{L}\p{N}_])_+(?=\S)|(?<=\S)_+(?![\p{L}\p{N}_])/gu, '')
}

/**
 * @param {string} contenu le fichier
 * @returns {object} { texte, titre } ; titre vide si le fichier n'en donne pas
 */
export function lireMarkdown (contenu) {
  let t = contenu.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n')
  let titre = ''

  // en-tête YAML (Obsidian, Jekyll…) : son titre, et rien d'autre
  const entete = t.match(/^---[ \t]*\n((?:[ \t]*\n|\w[\w-]*[ \t]*:.*\n|#.*\n|[ \t]+\S.*\n|-[ \t].*\n)*)(?:---|\.\.\.)[ \t]*(?:\n|$)/)
  if (entete && /^[\w-]+[ \t]*:/m.test(entete[1])) {
    titre = (entete[1].match(/^(?:title|titre)[ \t]*:[ \t]*(.*)$/mi)?.[1] || '').trim().replace(/^(["'])(.*)\1$/, '$2')
    t = t.slice(entete[0].length)
  }

  t = abriter(t.replace(/<!--[\s\S]*?-->/g, '').replace(/<br\s*\/?>[ \t]*\n/gi, '\n').replace(/<br\s*\/?>/gi, '\n'))

  const vers = []
  for (const brute of t.split('\n')) {
    let l = brute.replace(/^[ \t]*(?:>[ \t]?)+/, '') // citation
    if (/^[ \t]*\[\^?[^\]]+\]:[ \t]/.test(l) || /^[ \t]*(?:```|~~~)/.test(l)) continue // note, adresse, bloc
    if (/^[ \t]*(?:([-*_])[ \t]*)(?:\1[ \t]*){2,}$/.test(l)) l = '' // filet
    if (/^[ \t]*=+[ \t]*$/.test(l) && vers.some(v => v)) { // titre souligné de =
      const i = vers.findLastIndex(v => v)
      if (!titre && vers.slice(0, i).every(v => !v)) titre = vers.splice(i, 1)[0]
      continue
    }
    const tete = l.match(/^[ \t]{0,3}#{1,6}[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$/)
    l = sansMarques(tete ? tete[1] : l.replace(/\\$/, '')).trim()
    // le premier en-tête, avant tout vers, est le titre du poème ; les autres
    // (parties) restent, sans leurs #
    if (tete && vers.every(v => !v)) {
      if (!titre) { titre = l; continue }
      if (l === titre) continue
    }
    vers.push(l)
  }

  const propre = (s) => rendre(s.replace(/&(\w+);/g, (m, n) => ENTITES[n] ?? m)).normalize('NFC')
  return {
    texte: propre(vers.join('\n')).replace(/\n{3,}/g, '\n\n').replace(/^\n+|\s+$/g, ''),
    titre: propre(titre).slice(0, 200)
  }
}
