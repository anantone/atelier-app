// Exporter et reprendre son travail : rien n'est gardé sur le serveur, le
// fichier exporté est la seule copie durable d'une session.
//
// Fonctions pures : elles reçoivent l'état de l'éditeur et rendent du texte
// (ou lèvent une Error au message lisible). Un fichier importé n'est jamais
// injecté en HTML : il est vérifié ici (types, tailles, valeurs permises),
// puis passe par l'éditeur et l'analyse du serveur, qui revérifie tout.

export const FORMAT = 'atelier-poeme'
export const VERSION = 1

const LIMITES = { texte: 20000, titre: 200, lecture: 600, lectures: 200, vers: 300, versionsParVers: 20, lignes: 200, nomCalibration: 80 }
const MODES = ['auto', 'classique', 'contemporain']
const REGISTRES = ['soutenu', 'parle']
const CRITERES = ['rimes', 'echos', 'insistances', 'motifs_rythmiques']
// anciennes clés de critères, lues dans les fichiers d'avant le changement
export const ANCIENNES_CLES = { motifs_rythmiques: 'patterns_rythmiques' }
const valeurDe = (o, k) => o[k] ?? o[ANCIENNES_CLES[k]]

// ---------------------------------------------------------------------------
// export du travail complet (.json)
// ---------------------------------------------------------------------------

// Les chiffres d'une calibration importée, tels que le serveur les a rendus à
// l'import et les attend avec chaque analyse : jamais le nom donné. Une clé
// absente (calibration sans centiles, sans classes de mètre) disparaît du JSON.
export const chiffresCalibration = (c) => ({ stats: c.stats, n: c.n, centiles_score: c.centiles_score, classes: c.classes })

/**
 * @param {object} etat { titre, texte, lectures, versions (Map ligne -> [texte]),
 *   reglages: { mode, registre, calibration, poids }, calibrationImportee }
 * @returns {string} JSON indenté
 */
export function exporterTravail (etat) {
  const imp = etat.calibrationImportee
  return JSON.stringify({
    format: FORMAT,
    version: VERSION,
    exporte_le: new Date().toISOString(),
    titre: etat.titre || '',
    texte: etat.texte,
    lectures: etat.lectures,
    versions: Object.fromEntries([...etat.versions].filter(([, l]) => l.length)),
    reglages: etat.reglages,
    calibration_importee: imp ? { nom: imp.label, ...chiffresCalibration(imp) } : null
  }, null, 2) + '\n'
}

// ---------------------------------------------------------------------------
// reprise d'un travail exporté
// ---------------------------------------------------------------------------

const estObjet = (x) => x !== null && typeof x === 'object' && !Array.isArray(x)

function chaine (x, max, quoi) {
  if (typeof x !== 'string') throw new Error(`${quoi} : texte attendu`)
  if (x.length > max) throw new Error(`${quoi} : trop long (${max} caractères au plus)`)
  return x.normalize('NFC')
}

/**
 * Lit et vérifie un fichier exporté par exporterTravail.
 * @param {string} contenu
 * @returns {object} { titre, texte, lectures, versions (Map), reglages, calibrationImportee }
 */
export function lireTravail (contenu) {
  let d
  try { d = JSON.parse(contenu) } catch { throw new Error('fichier JSON mal formé') }
  if (!estObjet(d) || d.format !== FORMAT) throw new Error('ce fichier n\'est pas un travail exporté par l\'atelier')
  if (d.version !== VERSION) throw new Error(`version de fichier inconnue (${String(d.version).slice(0, 10)})`)

  const texte = chaine(d.texte, LIMITES.texte, 'texte').replace(/\r\n?/g, '\n')
  if (texte.split('\n').length > LIMITES.lignes) throw new Error(`texte : ${LIMITES.lignes} lignes au plus`)
  const titre = d.titre == null ? '' : chaine(d.titre, LIMITES.titre, 'titre')

  const lectures = {}
  if (d.lectures != null) {
    if (!estObjet(d.lectures)) throw new Error('lectures corrigées mal formées')
    const entrees = Object.entries(d.lectures)
    if (entrees.length > LIMITES.lectures) throw new Error('trop de lectures corrigées')
    for (const [vers, lue] of entrees) {
      lectures[chaine(vers, LIMITES.vers, 'vers d\'une lecture')] = chaine(lue, LIMITES.lecture, 'lecture corrigée')
    }
  }

  const versions = new Map()
  if (d.versions != null) {
    if (!estObjet(d.versions)) throw new Error('versions mal formées')
    for (const [cle, liste] of Object.entries(d.versions)) {
      const ligne = Number(cle)
      if (!Number.isInteger(ligne) || ligne < 0 || ligne >= LIMITES.lignes) throw new Error('versions : numéro de ligne invalide')
      if (!Array.isArray(liste) || liste.length > LIMITES.versionsParVers) throw new Error(`versions : ${LIMITES.versionsParVers} au plus par vers`)
      versions.set(ligne, liste.map(t => chaine(t, LIMITES.vers, 'version')))
    }
  }

  const r = estObjet(d.reglages) ? d.reglages : {}
  const reglages = {}
  if (MODES.includes(r.mode)) reglages.mode = r.mode
  if (REGISTRES.includes(r.registre)) reglages.registre = r.registre
  if (typeof r.calibration === 'string' && r.calibration.length <= 40) reglages.calibration = r.calibration
  if (estObjet(r.poids)) {
    reglages.poids = {}
    for (const k of CRITERES) {
      const w = valeurDe(r.poids, k)
      if (typeof w === 'number' && Number.isFinite(w)) reglages.poids[k] = Math.min(3, Math.max(0, w))
    }
  }

  let calibrationImportee = null
  if (d.calibration_importee != null) calibrationImportee = lireCalibration(d.calibration_importee)

  return { titre, texte, lectures, versions, reglages, calibrationImportee }
}

const finis = (...xs) => xs.every(x => typeof x === 'number' && Number.isFinite(x))

// Centiles d'une calibration (101 nombres croissants), ou rien : ils ne
// servent qu'à l'affichage en rangs, la calibration vaut sans eux.
function centiles (x) {
  const ok = Array.isArray(x) && x.length === 101 &&
    x.every((v, i) => typeof v === 'number' && Number.isFinite(v) && (i === 0 || x[i - 1] <= v))
  return ok ? x : undefined
}

// Forme compacte d'une calibration importée ; le serveur la revérifie à chaque
// analyse (bornes comprises). Mêmes champs, dans le même ordre, que la forme
// gardée à l'import (editeur.js) : rouvrir un travail retrouve la calibration
// déjà là au lieu d'en ajouter une copie.
function lireCalibration (c) {
  if (!estObjet(c) || !estObjet(c.stats)) throw new Error('calibration importée mal formée')
  const nom = chaine(c.nom ?? 'calibration importée', LIMITES.nomCalibration, 'nom de la calibration')
  const lue = { label: nom.trim() || 'calibration importée', ...lireNormes(c) }
  const centilesScore = centiles(c.centiles_score)
  if (centilesScore) lue.centiles_score = centilesScore
  // vers classique : normes par classe de mètre, qui changent le score
  if (c.classes != null) {
    if (!estObjet(c.classes) || !estObjet(c.classes.courts) || !estObjet(c.classes.longs)) {
      throw new Error('calibration importée : classes de mètre invalides')
    }
    lue.classes = { courts: lireNormes(c.classes.courts), longs: lireNormes(c.classes.longs) }
  }
  return lue
}

// { n, stats } : la calibration entière, ou une de ses classes de mètre.
function lireNormes (c) {
  if (!Number.isInteger(c.n) || c.n < 1) throw new Error('calibration importée : nombre de poèmes invalide')
  if (!estObjet(c.stats)) throw new Error('calibration importée mal formée')
  const stats = {}
  for (const k of CRITERES) {
    const st = valeurDe(c.stats, k)
    if (!estObjet(st) || !finis(st.moyenne, st.ecart_type)) throw new Error(`calibration importée : critère « ${k} » invalide`)
    stats[k] = { moyenne: st.moyenne, ecart_type: st.ecart_type }
    const cents = centiles(st.centiles)
    if (cents) stats[k].centiles = cents
    // rythme rapporté à la longueur des vers : sans lui, le score change
    const aj = st.ajustement_longueur
    if (aj != null) {
      if (!estObjet(aj) || !finis(aj.pente, aj.log_moyen)) throw new Error(`calibration importée : ajustement de « ${k} » invalide`)
      stats[k].ajustement_longueur = { pente: aj.pente, log_moyen: aj.log_moyen }
    }
  }
  return { n: c.n, stats }
}

// ---------------------------------------------------------------------------
// rapport d'analyse (.txt)
// ---------------------------------------------------------------------------

const signe = (x, cal) => x == null ? '—' : cal ? (x >= 0 ? '+' : '−') + Math.abs(x).toFixed(2) : x.toFixed(4)
const pad = (s, n) => String(s).padEnd(n)

const TYPES = { voyelle: 'assonance', consonne: 'allitération' }
const POSITIONS = { fin_de_vers: 'fin de vers', cesure: 'césure', groupe: 'fin de groupe' }

// Syllabes d'un vers en API : ˈ sur les syllabes accentuées (ˌ : accent de
// diction), | aux fins de groupe, ‖ à la césure (classique), · ailleurs.
function ligneApi (v, classique) {
  return v.syllables.map((s, i) => {
    const syl = (s.stress === 'diction' ? 'ˌ' : s.stress ? 'ˈ' : '') + s.text
    if (i === v.syllables.length - 1) return syl
    const cesure = classique && v.cesure === i
    return syl + (cesure ? ' ‖ ' : s.group_end ? ' | ' : '·')
  }).join('')
}

/**
 * @param {object} a analyse du serveur (POST /api/analyse)
 * @param {object} c contexte : { titre, lignes, lectures, cadre (texte), calibration (nom) }
 * @returns {string}
 */
export function rapportTexte (a, c) {
  const cal = a.calibrated
  const out = []
  out.push(`Atelier — rapport d'analyse`, '')
  out.push(`Poème : ${c.titre || 'Sans titre'}`)
  out.push(`Date : ${new Date().toLocaleString('fr-FR')}`)
  out.push(`Cadre : ${c.cadre}`, '')

  out.push(`Score du poème : ${signe(a.score, cal)}${cal ? ` σ (écarts-types par rapport au corpus « ${c.calibration} »)` : ' (densité brute, sans calibration)'}`, '')
  out.push('Critères')
  for (const k of a.criteria) {
    const v = cal ? k.z : k.density
    out.push(`  ${pad(k.label, 30)} ${pad(signe(v, cal), 8)} poids ${pad(k.weight, 4)} (brut ${k.raw.toFixed(2)}, densité ${k.density.toFixed(4)})`)
  }
  out.push('')

  out.push('Vers par vers')
  a.verses.forEach((v, i) => {
    const texte = (c.lignes[v.line] || '').trim()
    out.push(`  ${String(i + 1).padStart(3)}. ${texte}`)
    out.push(`       ${ligneApi(v, a.mode === 'classique')}`)
    // avec des accents de diction ˌ : la mesure coupée entre parenthèses,
    // la régularité comptée avec eux (comme l’éditeur)
    const mesures = v.mesures_diction ? v.mesures_diction.map(p => p.length > 1 ? `(${p.join('+')})` : p[0]).join('+') : (v.signature.join('+') || '—')
    const reg = v.gain_diction != null ? String(Math.round((v.regularity + v.gain_diction) * 10) / 10).replace('.', ',') : v.regularity
    const notes = [`${v.count} syll.`, `mesures ${mesures}`, `régularité ${reg}`]
    if (v.impose) notes.push('lecture corrigée à la main')
    out.push(`       ${notes.join(' · ')}`)
    for (const w of v.avertissements) out.push(`       ⚠ ${w}`)
  })
  out.push('')

  const reps = a.repetitions.slice(0, 20)
  out.push('Répétitions sonores (échos et insistances), par apport au score')
  if (!reps.length) out.push('  aucune')
  for (const r of reps) {
    const type = r.type === 'phone' ? TYPES[r.klass] : r.type === 'syllabe' ? 'syllabe' : 'syllabe inversée'
    const mots = [...new Set(r.occurrences.map(o => o.word).filter(Boolean))].slice(0, 8).join(', ')
    out.push(`  /${r.form}/  ${pad(type, 16)} ×${pad(r.occurrences.length, 4)} ${pad(r.total.toFixed(2), 6)} ${mots}`)
  }
  out.push('')

  const rimes = a.rhymes.slice(0, 20)
  out.push('Rimes et échos de position')
  if (!rimes.length) out.push('  aucun')
  for (const r of rimes) {
    const ou = [...new Set(r.occurrences.map(o => POSITIONS[o.klass] || o.klass))].join(', ')
    const mots = r.occurrences.map(o => `${o.word ?? '?'} (v${o.verse + 1})`).slice(0, 8).join(', ')
    out.push(`  /${r.form}/  ${pad(ou, 26)} ×${pad(r.occurrences.length, 4)} ${pad(r.total.toFixed(2), 6)} ${mots}`)
  }

  const lues = Object.entries(c.lectures)
  if (lues.length) {
    out.push('', 'Lectures corrigées à la main')
    for (const [vers, lue] of lues) out.push(`  ${vers}  →  ${lue}`)
  }
  out.push('', 'Analyse : scansion et claudel (https://github.com/anantone/claudel).')
  return out.join('\n') + '\n'
}
