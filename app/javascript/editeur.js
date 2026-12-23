import { EditorState, StateField, StateEffect, Transaction } from '@codemirror/state'
import {
  EditorView, Decoration, keymap, layer, drawSelection, highlightActiveLine, placeholder, gutter, GutterMarker
} from '@codemirror/view'
import { history, defaultKeymap, historyKeymap } from '@codemirror/commands'
import { exporterTravail, lireTravail, rapportTexte, chiffresCalibration, ANCIENNES_CLES } from './travail.js'
import { lireMarkdown } from './markdown.js'
import { pont } from './pont_natif.js'

// ---------------------------------------------------------------------------
// settings & persistence
// ---------------------------------------------------------------------------

// 16 couleurs, maximum de « répétitions colorées » : --c0 … --c15 de
// application.css, plus claires en thème sombre (des lettres bordeaux ou
// bleu nuit ne se lisent pas sur fond noir)
const PALETTE = Array.from({ length: 16 }, (_, i) => `var(--c${i})`)

const store = {
  get (key, fallback) {
    try { const v = localStorage.getItem('atelier.' + key); return v == null ? fallback : JSON.parse(v) } catch { return fallback }
  },
  // Stockage refusé (navigation privée stricte, quota, stockage désactivé) :
  // ce qui n'a pas pu être écrit sera perdu à la fermeture de l'onglet ; la
  // ligne d'état le dit tant qu'une clé reste en échec (CSS : body.sans-stockage).
  refusees: new Set(),
  set (key, value) {
    try {
      localStorage.setItem('atelier.' + key, JSON.stringify(value))
      this.refusees.delete(key)
    } catch {
      this.refusees.add(key)
    }
    document.body.classList.toggle('sans-stockage', this.refusees.size > 0)
  }
}

const settings = Object.assign({
  mode: 'auto',
  registre: 'soutenu',
  calibration: 'auto', // auto : celle du régime analysé (classique ou contemporain)
  weights: null, // null : poids par défaut de claudel, selon le régime du poème
  layers: { voyelle: true, consonne: true, syllabe: true, rimes: true, rythme: true, ipa: true },
  topk: 12,
  tab: 'sons'
}, store.get('settings', {}))
const saveSettings = () => store.set('settings', settings)
// Avant la calibration « auto » (2026-12-04), le défaut était « reference » :
// un navigateur qui l'avait gardé passe une fois à « auto ».
if (!settings.calibrationAuto) {
  if (settings.calibration === 'reference') settings.calibration = 'auto'
  settings.calibrationAuto = true
  saveSettings()
}

// ---------------------------------------------------------------------------
// state shared between editor and sidebar
// ---------------------------------------------------------------------------

let analysis = null // last server analysis (matches the doc it was applied to)
let index = null // derived lookup tables for the current analysis
let hotRep = null // repetition id under the mouse
let pinnedRep = null // repetition id clicked in the sidebar
let baseline = store.get('baseline', null)
let variants = new Map(Object.entries(store.get('variants', {})).map(([k, v]) => [Number(k), v])) // line number -> [text]
let variantScores = null // { line, results }
let apports = new Map() // line number -> /api/apport answer, for the analysis on screen
let docAnalyse = null // texte du poème quand l'analyse à l'écran a été faite
// Texte seul (bouton en haut de l'éditeur, Alt+T) : le poème sans marques,
// ligne phonétique, gouttières ni panneau latéral, et sans analyse tant qu'il
// dure. Les réglages d'Affichage n'y sont pour rien : ils reviennent tels
// quels en sortant. Gardé dans ce navigateur, à part des réglages.
let texteSeul = store.get('texteSeul', false)
// poème en cours : titre, lectures corrigées à la main
// { texte du vers => « syl-syl-… » }
let poeme = store.get('poeme', { titre: '' })
// Le poème à l'écran est-il un exemple du menu (son id), et a-t-il changé
// depuis son dernier export (pour un exemple : depuis qu'il a été ouvert) ?
// Absent (navigateur d'avant ce suivi) : déduit quand les exemples arrivent.
let chargement = false // vrai pendant le remplacement du texte (pas une frappe)
const etatDeduit = store.get('etatPoeme', null) == null
let etatPoeme = store.get('etatPoeme', null) || { exemple: null, modifie: !!store.get('doc', '').trim() }
function definirEtat (e) { etatPoeme = e; store.set('etatPoeme', e) }
function marquerModifie () {
  if (chargement || etatPoeme.modifie) return
  definirEtat({ ...etatPoeme, modifie: true })
}
let transcriptions = store.get('transcriptions', {})
const colorMaps = { sons: new Map(), rimes: new Map() } // stable form -> palette index

const POSITION_LABELS = { fin_de_vers: 'fin de vers', cesure: 'césure', groupe: 'fin de groupe' }
// ponctuation collée à un mot (espaces fines ou insécables comprises) : « mort, », « vie ! »
const PONCTUATION_APRES_MOT = /^([\s\u00a0\u202f]*)[.,;:!?…)\]}»”"]+/
const CRIT_LABELS = { rimes: 'Rimes et rimes internes', echos: 'Échos de syllabes', insistances: 'Assonances et allitérations', motifs_rythmiques: 'Motifs rythmiques' }
const CRIT_SHORT = { rimes: 'rimes', echos: 'échos', insistances: 'insistances', motifs_rythmiques: 'rythme' }
// Poids par défaut, choisis par claudel selon le régime du poème : en vers
// classique, les rimes font la moitié des échos sonores, échos libres et
// insistances un quart chacun, le rythme pèse autant que les rimes ; en vers
// contemporain, rimes et échos libres échangent leurs poids. L'atelier
// n'envoie ses poids que si on les a réglés (settings.weights non nul).
const POIDS_PAR_REGIME = {
  classique: { rimes: 1, echos: 0.5, insistances: 0.5, motifs_rythmiques: 1 },
  contemporain: { rimes: 0.5, echos: 1, insistances: 0.5, motifs_rythmiques: 1 }
}
// Renomme sur place les anciennes clés de critères d'un objet (poids, stats
// d'une calibration importée) gardé par le navigateur.
function renommerCles (o) {
  if (!o || typeof o !== 'object') return
  for (const [cle, ancienne] of Object.entries(ANCIENNES_CLES)) {
    if (!(ancienne in o)) continue
    if (!(cle in o)) o[cle] = o[ancienne]
    delete o[ancienne]
  }
}

// réglages gardés par un navigateur : les anciens poids par défaut (ou des
// poids d'avant les critères actuels) redeviennent « par défaut » ; une
// ancienne clé de critère (patterns_rythmiques) prend son nom d'aujourd'hui
{
  renommerCles(settings.weights)
  const w = settings.weights
  const egaux = (a, b) => Object.keys(b).every(k => Number(a[k]) === b[k])
  if (w && (!('rimes' in w) || egaux(w, POIDS_PAR_REGIME.classique))) settings.weights = null
}

// Poids appliqués : ceux réglés à la main, sinon ceux que claudel a pris pour
// la dernière analyse, sinon les défauts du régime choisi (classique si auto).
function poidsEffectifs () {
  if (settings.weights) return settings.weights
  if (analysis && analysis.criteria) return Object.fromEntries(analysis.criteria.map(c => [c.key, c.weight]))
  return POIDS_PAR_REGIME[settings.mode === 'contemporain' ? 'contemporain' : 'classique']
}
// Calibrations importées (claudel --calibrer), gardées dans ce navigateur
// seulement : { key: 'importee:…', label, n, stats: { critère: { moyenne,
// ecart_type, centiles, ajustement_longueur } }, centiles_score, classes }.
// Ses chiffres (chiffresCalibration) partent avec chaque analyse ; le nom
// donné ne quitte pas le navigateur.
let importees = store.get('calibrations-importees', []).filter(c => c && typeof c.key === 'string' && c.stats)
importees.forEach(c => renommerCles(c.stats))
const saveImportees = () => store.set('calibrations-importees', importees)
const importeeChoisie = () => importees.find(c => c.key === settings.calibration)

let calibrations = [ // replaced by GET /api/calibrations
  { key: 'reference', label: 'Contemporain (nés depuis 1920)' },
  { key: 'moderne', label: 'Moderne, vers libre (nés 1840–1919)' },
  { key: 'classique', label: 'Classique, vers mesuré' }
]

// The analysis frame (what the settings page decides). A reference score is
// only comparable with scores computed in the same frame.
// Calibration du cadre : pour « auto », celle que le serveur a prise pour la
// dernière analyse (un score ne se compare qu'à un score du même corpus, et
// « auto » sur un poème contemporain vaut « reference »).
const calibrationCadre = () => settings.calibration === 'auto' ? (analysis && analysis.calibration) || 'auto' : settings.calibration
const frameKey = () => JSON.stringify([settings.mode, settings.registre, calibrationCadre(),
  settings.weights ? Object.keys(CRIT_SHORT).map(k => Number(settings.weights[k] ?? 1)) : 'défaut'])
const baselineComparable = () => !!(baseline && analysis && baseline.calibrated === analysis.calibrated &&
  (baseline.frame ? baseline.frame === frameKey() : baseline.calibration === settings.calibration))

const $ = (sel) => document.querySelector(sel)
const metaContent = (name) => { const m = document.querySelector(`meta[name="${name}"]`); return m ? m.content : '' }

// ---------------------------------------------------------------------------
// lookup tables
// ---------------------------------------------------------------------------

function layerOf (rep) {
  if (rep.type === 'phone') return rep.klass // voyelle | consonne
  return 'syllabe' // syllabe | inversee
}

function typeLabel (rep) {
  if (rep.type === 'phone') return rep.klass === 'voyelle' ? 'assonance' : 'allitération'
  return rep.type === 'syllabe' ? 'syllabe' : 'syllabe inversée'
}

// Assigns palette colors to the shown repetitions, keeping colors stable
// across edits for forms that stay on screen.
function assignColors (map, reps) {
  const keep = new Set(reps.map(r => r.key))
  for (const k of [...map.keys()]) if (!keep.has(k)) map.delete(k)
  const used = new Set(map.values())
  for (const r of reps) {
    if (map.has(r.key)) continue
    const free = PALETTE.findIndex((_, i) => !used.has(i))
    if (free < 0) break
    map.set(r.key, free); used.add(free)
  }
  for (const r of reps) r.color = map.has(r.key) ? PALETTE[map.get(r.key)] : null
}

function buildIndex (a) {
  const loc = [] // abs phone -> { vi, si, k }
  a.verses.forEach((v, vi) => v.syllables.forEach((s, si) => s.phones.forEach((_, k) => { loc[s.start + k] = { vi, si, k } })))
  const wordOfAbs = (abs) => { const l = loc[abs]; return l ? [l.vi, a.verses[l.vi].syllables[l.si].word] : null }

  const reps = a.repetitions.map(r => ({ ...r, key: r.type + ':' + r.form, layer: layerOf(r) }))
  const rhymes = a.rhymes.map(r => ({ ...r, key: 'rime:' + r.form }))
  const rhythm = (a.rhythm || []).map(m => ({ ...m, color: null }))
  const byId = new Map([...reps, ...rhymes, ...rhythm].map(r => [r.id, r]))

  const shown = reps.filter(r => settings.layers[r.layer]).slice(0, settings.topk)
  assignColors(colorMaps.sons, shown)
  for (const r of reps) if (!shown.includes(r)) r.color = null
  const shownRhymes = settings.layers.rimes ? rhymes.slice(0, 12) : []
  assignColors(colorMaps.rimes, shownRhymes)
  for (const r of rhymes) if (!shownRhymes.includes(r)) r.color = null

  // per-phone / per-syllable / per-word lists of repetitions (rank order)
  const phoneReps = new Map(); const sylReps = new Map(); const wordReps = new Map()
  const push = (m, k, r) => { if (!m.has(k)) m.set(k, []); if (!m.get(k).includes(r)) m.get(k).push(r) }
  for (const r of reps) {
    for (const o of r.occurrences) {
      if (r.type === 'phone') push(phoneReps, o.start, r)
      else { const l = loc[o.start]; if (l) push(sylReps, l.vi + ':' + l.si, r) }
      const w = wordOfAbs(o.start); if (w && w[1] != null) push(wordReps, w.join(':'), r)
    }
  }
  const phoneRhyme = new Map(); const wordRhymes = new Map()
  for (const r of rhymes) {
    for (const o of r.occurrences) {
      for (let p = o.start; p <= o.stop; p++) if (!phoneRhyme.has(p)) phoneRhyme.set(p, r)
      const w = wordOfAbs(o.stop); if (w && w[1] != null) push(wordRhymes, w.join(':'), r)
    }
  }
  return { loc, reps, rhymes, rhythm, byId, phoneReps, sylReps, wordReps, phoneRhyme, wordRhymes }
}

// ---------------------------------------------------------------------------
// editor decorations
// ---------------------------------------------------------------------------

const tint = (color, pct) => `color-mix(in srgb, ${color} ${pct}%, transparent)`

// The phonetic rows live in an overlay layer, not in the editable content:
// block widgets next to the cursor make text insertion at line end fragile.
// Each verse line gets bottom padding (line decoration) and the layer draws
// its row in that space.
const IPA_ROW = 30 // px reserved under each verse line
let generation = 0 // bumped on each analysis refresh (marker identity)

// Lecture corrigée sur la ligne phonétique même (✎ ou Alt+L) : le vers en
// cours d'édition (son texte, clé de transcriptions) et l'état du champ sont
// gardés ici, hors du calque, qui est redessiné à chaque analyse.
let edition = null // { texte, valeur, debut, fin }

const texteDuVers = v => v && v.line < view.state.doc.lines ? view.state.doc.line(v.line + 1).text.trim() : ''

function redessinerIpa () {
  generation++
  view.dispatch({ effects: refreshDecos.of(null) })
}

function ouvrirLecture (vi) {
  const v = analysis && analysis.verses[vi]
  const texte = texteDuVers(v)
  if (!texte || texteSeul || !settings.layers.ipa) return false
  const valeur = v.reading || v.syllables.map(s => s.text).join('-')
  edition = { texte, valeur, initiale: valeur, debut: valeur.length, fin: valeur.length }
  redessinerIpa()
  // le champ n'apparaît qu'au prochain dessin du calque : d'ici là, rien de
  // ce qui est tapé ne doit aller dans le poème
  view.contentDOM.blur()
  return true
}

// Alt+L : la lecture du vers où est le curseur
function lectureDuVersCourant () {
  const lineNo = cursorLine()
  const vi = analysis ? analysis.verses.findIndex(x => x.line === lineNo) : -1
  return vi >= 0 && ouvrirLecture(vi)
}

// appliquer : impose edition.valeur (vide = revenir à la lecture calculée),
// sauf si rien n'a changé (la lecture calculée ne devient pas « corrigée »)
function fermerLecture (appliquer, { rendreLeFocus = true } = {}) {
  if (!edition) return
  const { texte, valeur, initiale } = edition
  edition = null
  redessinerIpa()
  if (appliquer && valeur !== initiale) imposerLecture(texte, valeur)
  if (rendreLeFocus) rendreFocus()
}

// Icônes en SVG : les caractères ✎ et ↺ sont trop fins dans la plupart des
// polices pour se reconnaître en petit
const ICONE = {
  crayon: '<path d="M4 20h4L19 9l-4-4L4 16z"/><path d="M13.5 6.5l4 4"/>',
  retour: '<path d="M4 4v6h6"/><path d="M5.5 15a7 7 0 1 0 1.6-7.3L4 10"/>'
}
function icone (nom) {
  return `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${ICONE[nom]}</svg>`
}

function champLecture (texte) {
  const input = document.createElement('input')
  input.type = 'text'; input.className = 'lecture-en-ligne'; input.spellcheck = false
  input.value = edition.valeur
  input.setAttribute('aria-label', 'Lecture du vers')
  input.title = (analysis && analysis.diction
    ? 'Syllabes séparées par « - », | en fin de groupe (son accent ˈ suit), ˌ devant un accent de diction'
    : 'Syllabes séparées par « - », ˈ devant une syllabe accentuée, | en fin de groupe') +
    ' — Entrée ou clic ailleurs pour appliquer, Échap pour annuler'
  const suivre = () => { if (edition) Object.assign(edition, { valeur: input.value, debut: input.selectionStart, fin: input.selectionEnd }) }
  // largeur du contenu ; le CSS la borne entre la moitié et toute la ligne
  const ajuster = () => {
    input.style.width = '0'
    input.style.width = (input.scrollWidth + 2) + 'px' // + bordures
  }
  input.addEventListener('input', ajuster)
  input.addEventListener('input', suivre)
  input.addEventListener('keyup', suivre)
  input.addEventListener('click', suivre)
  input.addEventListener('keydown', e => {
    if (e.key === 'Enter') { e.preventDefault(); fermerLecture(true) }
    if (e.key === 'Escape') { e.preventDefault(); fermerLecture(false) }
  })
  // quitter le champ applique ; un champ retiré par un nouveau dessin du calque
  // (analyse, mise en page) n'est pas un départ : son remplaçant reprend
  input.addEventListener('blur', () => setTimeout(() => {
    if (edition && edition.texte === texte && input.isConnected && document.activeElement !== input) fermerLecture(true, { rendreLeFocus: false })
  }, 0))
  // le calque insère le champ juste après ce dessin, dans la même tâche
  queueMicrotask(() => {
    if (!input.isConnected || !edition) return
    ajuster()
    input.focus()
    input.setSelectionRange(edition.debut, edition.fin)
  })
  return input
}

class IpaMarker {
  constructor (vi, left, top, width) { this.vi = vi; this.left = left; this.top = top; this.width = width; this.gen = generation }
  eq (o) { return o.gen === this.gen && o.vi === this.vi && o.left === this.left && o.top === this.top && o.width === this.width }
  draw () { const el = renderIpa(this.vi); this.place(el); return el }
  update (dom, prev) { if (prev.gen !== this.gen || prev.vi !== this.vi) return false; this.place(dom); return true }
  place (el) {
    el.style.left = this.left + 'px'; el.style.top = this.top + 'px'; el.style.width = this.width + 'px'
    requestAnimationFrame(() => serrerIpa(el))
  }
}

const ipaLayer = layer({
  above: true,
  class: 'ipa-layer',
  update: (update) => update.docChanged || update.geometryChanged || update.viewportChanged ||
    update.transactions.some(tr => tr.effects.some(e => e.is(refreshDecos))),
  markers (view) {
    if (texteSeul || !analysis || !settings.layers.ipa) return []
    const scroll = view.scrollDOM.getBoundingClientRect()
    const baseLeft = scroll.left - view.scrollDOM.scrollLeft * view.scaleX
    const baseTop = scroll.top - view.scrollDOM.scrollTop * view.scaleY
    const content = view.contentDOM.getBoundingClientRect()
    const left = (content.left - baseLeft) / view.scaleX + 2
    const width = view.contentDOM.clientWidth - 4
    const out = []
    view.state.field(decoField).between(view.viewport.from, view.viewport.to, (from, _to, deco) => {
      if (deco.spec.ipaVerse == null || !analysis.verses[deco.spec.ipaVerse]) return
      const block = view.lineBlockAt(from)
      const top = (view.documentTop + block.bottom * view.scaleY - baseTop) / view.scaleY - IPA_ROW
      out.push(new IpaMarker(deco.spec.ipaVerse, left, top, width))
    })
    return out
  }
})

function colorKeys () { return [...colorMaps.sons.entries(), ...colorMaps.rimes.entries()].flat() }

// Ligne phonétique trop longue pour sa place : les syllabes passent avant les
// chiffres du vers, qu'on retrouve dans le panneau « Vers » et au survol du
// compte. D'abord sans les mesures (serre) : elles s'allongent avec le
// nombre de groupes et se lisent déjà aux « | » de la ligne ; la régularité,
// courte, ne se lit nulle part ailleurs sur la ligne. Puis sans les mots
// « syll. » et « rég. » (tres-serre : « 12 · 2,9 »), enfin sans chiffres,
// sauf si le compte porte un avertissement (⚠ ; serre-max). Si les syllabes
// débordent encore, elles défilent (glissé latéral du pavé ou de la souris,
// Maj+molette, doigt), un fondu marquant le côté caché (marquerDefilement).
const petitEcran = window.matchMedia('(max-width: 600px)')
function serrerIpa (el) {
  const syls = el.querySelector('.syls')
  if (!syls || !el.isConnected) return
  el.classList.remove('serre', 'tres-serre', 'serre-max')
  // téléphone : les chiffres sont déjà réduits au compte (CSS)
  if (!petitEcran.matches) {
    const deborde = () => syls.scrollWidth > syls.clientWidth + 1
    for (const niveau of ['serre', 'tres-serre', 'serre-max']) {
      if (!deborde()) break
      el.classList.add(niveau)
    }
  }
  // une analyse redessine la ligne : elle reste où on l'avait fait défiler
  const garde = defilementIpa.get(el.dataset.texte)
  if (garde) syls.scrollLeft = garde
  marquerDefilement(syls)
}

// Position de défilement des lignes phonétiques, par texte du vers.
const defilementIpa = new Map()
function marquerDefilement (syls) {
  const reste = syls.scrollWidth - syls.clientWidth - syls.scrollLeft
  syls.classList.toggle('suite-gauche', syls.scrollLeft > 1)
  syls.classList.toggle('suite-droite', reste > 1)
}

function renderIpa (vi) {
  const v = analysis.verses[vi]
  const root = document.createElement('div'); root.className = 'ipa'
  const texte = texteDuVers(v)
  const corrigee = !!transcriptions[texte]
  if (edition && edition.texte === texte) {
    root.classList.add('edition')
    const champ = champLecture(texte)
    // ↺ dès que la lecture diffère de la calculée : corrigée, ou en cours de modification
    const retablir = document.createElement('button')
    retablir.type = 'button'; retablir.className = 'retablir-lecture'; retablir.innerHTML = icone('retour')
    retablir.title = 'Revenir à la lecture calculée'; retablir.setAttribute('aria-label', retablir.title)
    retablir.addEventListener('mousedown', e => e.preventDefault()) // garder le focus du champ
    retablir.addEventListener('click', () => { edition.valeur = ''; fermerLecture(true) })
    const montrer = () => { retablir.hidden = !(corrigee || champ.value !== edition.initiale) }
    champ.addEventListener('input', montrer)
    montrer()
    root.append(champ, retablir)
    return root
  }
  root.dataset.vers = vi // double-clic : corriger la lecture
  root.dataset.texte = texte
  const syls = document.createElement('span'); syls.className = 'syls'
  syls.addEventListener('scroll', () => {
    if (syls.scrollLeft > 0) defilementIpa.set(texte, syls.scrollLeft)
    else defilementIpa.delete(texte)
    marquerDefilement(syls)
  }, { passive: true })
  v.syllables.forEach((s, si) => {
    const span = document.createElement('span'); span.className = 'syl'
    span.dataset.vi = vi; span.dataset.si = si
    const sr = index.sylReps.get(vi + ':' + si) || []
    for (const r of sr) span.classList.add('r-' + r.id)
    const colored = sr.find(r => r.color)
    if (colored) { span.style.textDecoration = 'underline'; span.style.textDecorationColor = colored.color }
    if (sr[0]) span.dataset.rep = (colored || sr[0]).id
    if (settings.layers.rythme && s.stress) {
      const m = document.createElement('span'); m.className = 'stress'
      m.textContent = s.stress === 'diction' ? 'ˌ' : 'ˈ'
      if (s.stress === 'diction') m.classList.add('diction')
      m.title = s.stress === 'phrase'
        ? (analysis.diction ? 'accent de groupe (suit la fin du groupe)' : 'accent de groupe')
        : s.stress === 'diction' ? 'accent de diction (plus faible ; un clic l’ôte)' : 'temps (accent de lecture)'
      span.append(m)
    }
    s.phones.forEach((p, k) => {
      const abs = s.start + k
      const ph = document.createElement('span'); ph.className = 'ph'; ph.textContent = p
      const pr = index.phoneReps.get(abs) || []
      for (const r of pr) ph.classList.add('r-' + r.id)
      const colored = pr.find(r => r.color)
      if (colored) { ph.style.color = colored.color; if (colored.klass === 'voyelle') ph.classList.add('v') }
      const rh = index.phoneRhyme.get(abs)
      if (rh) { ph.classList.add('r-' + rh.id); if (rh.color) ph.style.backgroundColor = tint(rh.color, 28) }
      const tip = [...pr.map(r => `${typeLabel(r)} /${r.form}/ ×${r.occurrences.length}`), ...(rh ? [`rime /${rh.form}/ ×${rh.occurrences.length}`] : [])]
      if (tip.length) { ph.title = tip.join('\n'); ph.dataset.rep = (colored || rh || pr[0]).id }
      span.append(ph)
    })
    syls.append(span)
    if (si < v.syllables.length - 1) {
      const sep = document.createElement('span')
      const cesure = v.cesure === si
      // césure au milieu d'un mot : aucun groupe ne peut s'y arrêter
      const suivante = v.syllables[si + 1]
      const dansUnMot = s.word != null && suivante && suivante.word === s.word
      if (settings.layers.rythme && cesure && dansUnMot) {
        sep.className = 'gsep cesure traversee'; sep.textContent = '‖'
        const mot = v.words[s.word] ? v.words[s.word].surface : ''
        sep.title = `Césure au milieu d'un mot (${mot}) : le groupe la traverse`
        syls.append(sep)
        return
      } else if (settings.layers.rythme && cesure) {
        // la césure est fixe (mètre) ; le groupe peut s'y arrêter (‖ plein)
        // ou la traverser (‖ pâle) : un clic coupe ou réunit le groupe
        sep.className = 'gsep cesure' + (s.group_end ? '' : ' traversee'); sep.textContent = '‖'
        sep.title = s.group_end
          ? 'Césure, où finit un groupe — cliquer pour que le groupe la traverse'
          : 'Césure traversée par un groupe — cliquer pour y finir le groupe'
      } else if (settings.layers.rythme && s.group_end) {
        sep.className = 'gsep'; sep.textContent = '|'; sep.title = 'Fin de groupe — cliquer pour réunir les deux groupes'
      } else {
        sep.className = 'sep'; sep.textContent = '·'; sep.title = 'Cliquer pour couper le groupe ici'
      }
      sep.dataset.vi = vi; sep.dataset.coupe = si
      syls.append(sep)
    }
  })
  const meta = document.createElement('span'); meta.className = 'meta'
  // sur un téléphone, seul le compte reste (CSS : .meta-suite) ; une ligne
  // trop longue perd d'abord .meta-mesures, puis les mots .meta-mot (serrerIpa)
  const mot = texte => { const el = document.createElement('span'); el.className = 'meta-mot'; el.textContent = texte; return el }
  const suite = document.createElement('span'); suite.className = 'meta-suite'
  const mes = document.createElement('span'); mes.className = 'meta-mesures'
  const mesures = mesuresTexte(v)
  mes.textContent = ` · ${mesures}`
  suite.append(mes, ' · ', mot('rég. '), regularite(v))
  meta.append(String(v.count), mot(' syll.'), suite)
  meta.title = `${v.count} syll. · ${mesures} · rég. ${regularite(v)}` +
    (v.mesures_diction ? '\n(…) : mesure coupée par un accent de diction ˌ ; la régularité compte les ˌ à leur poids dans le score' : '')
  if (v.avertissements.length) { meta.classList.add('warn'); meta.title += '\n' + v.avertissements.join('\n'); meta.append(' ⚠') }
  const editer = document.createElement('button')
  editer.type = 'button'; editer.className = 'editer-lecture' + (v.impose ? ' impose' : ''); editer.innerHTML = icone('crayon')
  editer.dataset.lecture = vi
  editer.title = (v.impose ? 'Lecture corrigée à la main — la modifier' : 'Corriger la lecture') + (ecranTactile.matches ? '' : ' (clic droit sur la ligne phonétique, ou Alt+L)')
  editer.setAttribute('aria-label', editer.title)
  root.append(syls, editer, meta)
  return root
}

// Mesures d'un vers : « 4+2+2 », ou avec des accents de diction ˌ la
// mesure coupée entre parenthèses, « (2+2)+2+2 ».
function mesuresTexte(v, sep = '+') {
  if (!v.mesures_diction) return v.signature.join(sep) || '—'
  return v.mesures_diction.map(p => p.length > 1 ? `(${p.join(sep)})` : p[0]).join(sep)
}

// Régularité du vers telle que le score la compte : avec des accents de
// diction ˌ, celle des groupes plus ce que les ˌ y ajoutent à leur poids
// (gain_diction), « 3,2 » ; sinon celle des groupes, « 2 ».
function regularite(v) {
  const r = v.regularity + (v.mesures_diction && v.gain_diction != null ? v.gain_diction : 0)
  return (Math.round(r * 10) / 10).toLocaleString('fr-FR', { maximumFractionDigits: 1 })
}

// Marks on the exact letters of each repeated sound: text colour for a sound
// (assonance / alliteration), underline for a syllable, background for a
// rhyme. Letters are collected per character, then runs of characters with
// the same marks become one decoration (so a hovered syllable is outlined
// in one piece, not letter by letter).
function letterMarks (v, vi, line) {
  const len = line.length
  const chars = Array.from({ length: len }, () => ({ reps: new Set(), color: null, under: null, bg: null, hot: null }))
  v.syllables.forEach((s, si) => {
    const sr = index.sylReps.get(vi + ':' + si) || []
    const syl = sr.find(r => r.color)
    s.phones.forEach((_, k) => {
      const range = s.letters[k]
      if (!range) return // silent: no letters
      const abs = s.start + k
      const pr = index.phoneReps.get(abs) || []
      const ph = pr.find(r => r.color)
      const rh = index.phoneRhyme.get(abs)
      for (let c = range[0]; c < Math.min(range[1], len); c++) {
        const ch = chars[c]
        for (const r of [...pr, ...sr]) ch.reps.add(r.id)
        if (rh) ch.reps.add(rh.id)
        if (ph && !ch.color) ch.color = ph.color
        if (syl && !ch.under) ch.under = syl.color
        if (rh && rh.color && !ch.bg) ch.bg = rh.color
        ch.hot = ch.hot || (rh && rh.color && rh) || syl || ph || rh || sr[0] || pr[0] || null
      }
    })
  })
  const attrsOf = (ch) => {
    if (!ch.reps.size) return null
    const style = []
    if (ch.color) style.push(`color:${ch.color}`)
    if (ch.under) style.push(`text-decoration:underline;text-decoration-color:${ch.under}`)
    if (ch.bg) style.push(`background-color:${tint(ch.bg, 24)}`)
    const attrs = { class: ['l', ...[...ch.reps].map(id => 'r-' + id)].join(' ') }
    if (style.length) attrs.style = style.join(';')
    if (ch.hot) attrs['data-rep'] = ch.hot.id
    return attrs
  }
  const out = []
  let start = 0; let key = null; let attrs = null
  for (let c = 0; c <= len; c++) {
    const a = c < len ? attrsOf(chars[c]) : null
    const k = a && JSON.stringify(a)
    if (k === key) continue
    if (attrs) out.push([line.from + start, line.from + c, Decoration.mark({ attributes: attrs })])
    start = c; key = k; attrs = a
  }
  return out
}

function buildDecorations (state) {
  generation++
  if (texteSeul || !analysis || !index) return Decoration.none
  const doc = state.doc
  const items = [] // [from, to, deco]
  analysis.verses.forEach((v, vi) => {
    if (v.line >= doc.lines) return
    const line = doc.line(v.line + 1)
    // exact letters when scansion could align them (letters per phone),
    // whole words otherwise
    const byLetter = v.syllables.length > 0 && v.syllables.every(s => s.letters)
    if (byLetter) letterMarks(v, vi, line).forEach(m => items.push(m))
    v.words.forEach((w, wi) => {
      const from = line.from + w.from; const to = line.from + w.to
      if (to > line.to) return
      const reps = byLetter ? [] : index.wordReps.get(vi + ':' + wi) || []
      const rhymes = byLetter ? [] : index.wordRhymes.get(vi + ':' + wi) || []
      const classes = ['w', ...reps.map(r => 'r-' + r.id), ...rhymes.map(r => 'r-' + r.id)]
      const style = []
      const rh = rhymes.find(r => r.color)
      if (rh) style.push(`background-color:${tint(rh.color, 24)}`)
      const syl = reps.find(r => r.color && r.layer === 'syllabe')
      if (syl) style.push(`text-decoration:underline;text-decoration-color:${syl.color}`)
      const hot = rh || syl || reps.find(r => r.color) || rhymes[0] || reps[0]
      const attrs = { class: classes.join(' ') }
      if (style.length) attrs.style = style.join(';')
      if (hot) attrs['data-rep'] = hot.id
      if (settings.layers.rythme && w.fin != null) {
        // group boundary drawn by CSS (::after), so no widget sits in the text
        const s = v.syllables[w.fin]
        const cesure = v.cesure === w.fin
        const marque = cesure ? ['gces', ...(s && s.group_end ? [] : ['traversee'])] : (s && s.group_end ? ['gend'] : [])
        // la ponctuation qui suit le mot reste avant la marque : « mort, | » et non « mort |, »
        const ponct = marque.length && PONCTUATION_APRES_MOT.exec(line.text.slice(w.to))
        if (ponct) items.push([to + ponct[1].length, to + ponct[0].length, Decoration.mark({ class: ['ponct', ...marque].join(' ') })])
        else classes.push(...marque)
      }
      attrs.class = classes.join(' ')
      if (classes.length > 1 || style.length) items.push([from, to, Decoration.mark({ attributes: attrs })])
    })
    if (settings.layers.ipa) items.push([line.from, line.from, Decoration.line({ class: 'has-ipa', ipaVerse: vi })])
    // motifs rythmiques du vers : la ligne entière s'éclaire au survol du motif
    const motifs = index.rhythm.filter(m => m.verses.includes(vi))
    if (motifs.length) items.push([line.from, line.from, Decoration.line({ class: motifs.map(m => 'r-' + m.id).join(' ') })])
  })
  return Decoration.set(items.map(([f, t, d]) => d.range(f, t)), true)
}

const refreshDecos = StateEffect.define()

// gutter badge: how many other versions are kept for the line (Alt+↑/↓)
class VersionsMarker extends GutterMarker {
  constructor (n) { super(); this.n = n }
  eq (o) { return o.n === this.n }
  toDOM () {
    const el = document.createElement('span'); el.className = 'versions-badge'; el.textContent = this.n
    el.title = `${this.n} autre${this.n > 1 ? 's' : ''} version${this.n > 1 ? 's' : ''} de ce vers (Alt+↑/↓)`
    return el
  }
}

const versionsGutter = gutter({
  class: 'cm-versions-gutter',
  lineMarker (view, block) {
    const line = view.state.doc.lineAt(block.from)
    const n = (variants.get(line.number - 1) || []).filter(t => t !== line.text).length
    return n ? new VersionsMarker(n) : null
  },
  lineMarkerChange: (update) => update.docChanged || update.transactions.some(tr => tr.effects.some(e => e.is(refreshDecos))),
  initialSpacer: () => new VersionsMarker(9)
})

// gutter bar: the line's share of what makes the score (Claudel.par_vers)
class ApportMarker extends GutterMarker {
  constructor (frac, title) { super(); this.frac = frac; this.title = title }
  eq (o) { return o.frac === this.frac && o.title === this.title }
  toDOM () {
    const el = document.createElement('span'); el.className = 'apport-bar'
    const fill = document.createElement('span'); fill.style.width = `${Math.round(this.frac * 100)}%`
    el.appendChild(fill); el.title = this.title
    return el
  }
}

const apportGutter = gutter({
  class: 'cm-apport-gutter',
  lineMarker (view, block) {
    if (!analysis) return null
    const n = view.state.doc.lineAt(block.from).number - 1
    const v = analysis.verses.find(x => x.line === n)
    if (!v || !v.apport) return null
    const tot = apportsDuPoeme()
    return new ApportMarker(tot.max > 0 ? v.apport.value / tot.max : 0, titreApport(v, tot))
  },
  lineMarkerChange: (update) => update.transactions.some(tr => tr.effects.some(e => e.is(refreshDecos))),
  initialSpacer: () => new ApportMarker(0, '')
})

const decoField = StateField.define({
  create: () => Decoration.none,
  update (decos, tr) {
    for (const e of tr.effects) if (e.is(refreshDecos)) return buildDecorations(tr.state)
    return tr.docChanged ? decos.map(tr.changes) : decos
  },
  provide: f => EditorView.decorations.from(f)
})

// ---------------------------------------------------------------------------
// server
// ---------------------------------------------------------------------------

let requestSeq = 0
let timer = null

function cursorLine () { return view.state.doc.lineAt(view.state.selection.main.head).number - 1 }

function scheduleAnalysis (delay = 280) {
  clearTimeout(timer)
  if (texteSeul) return // relancée en sortant du texte seul
  timer = setTimeout(runAnalysis, delay)
}

function corpsCalibration () {
  const imp = importeeChoisie()
  return imp
    ? { calibration: 'importee', calibration_importee: chiffresCalibration(imp) }
    : { calibration: settings.calibration.startsWith('importee:') ? 'auto' : settings.calibration }
}

// Lectures corrigées des vers du poème (et des versions à l'essai) : celle
// d'un vers modifié depuis reste dans le navigateur — annuler la modification
// la retrouve — mais ne part plus avec chaque demande. Le serveur en accepte
// une par vers : sans ce tri, un long travail de corrections finissait par
// faire refuser toutes les analyses.
function lecturesUtiles (textes) {
  const vers = new Set(textes.map(t => t.trim()))
  return Object.fromEntries(Object.entries(transcriptions).filter(([t]) => vers.has(t)))
}

function requestBody (extra) {
  const lines = view.state.doc.toString().split('\n')
  return {
    lines,
    mode: settings.mode,
    registre: settings.registre,
    ...corpsCalibration(),
    ...(settings.weights ? { weights: settings.weights } : {}),
    transcriptions: lecturesUtiles([...lines, ...((extra && extra.candidates) || [])]),
    ...extra
  }
}

// pas de cookie ni de jeton : le serveur vérifie l'origine de la demande
async function post (url, body) {
  let res
  try {
    res = await fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      credentials: 'omit',
      body: JSON.stringify(body)
    })
  } catch {
    throw new Error('serveur injoignable (connexion ?)') // le message du navigateur est en anglais
  }
  const json = await res.json().catch(() => ({}))
  if (!res.ok) throw Object.assign(new Error(json.error || `le serveur a répondu ${res.status}`), { status: res.status })
  return json
}

// Une analyse interrompue pour sa durée (503) a laissé au serveur les vers
// déjà lus : la même demande, renvoyée une fois, finit le plus souvent (long
// poème collé d'un coup). Pas si une autre demande est partie entre-temps.
async function analyser (body, seq) {
  try {
    return await post('/api/analyse', body)
  } catch (err) {
    if (err.status !== 503 || seq !== requestSeq) throw err
    setStatus('analyse longue, nouvel essai…')
    await new Promise(resolve => setTimeout(resolve, 600))
    if (seq !== requestSeq) throw err
    return post('/api/analyse', body)
  }
}

async function runAnalysis () {
  const seq = ++requestSeq
  const docText = view.state.doc.toString()
  setStatus('analyse…')
  const t0 = performance.now()
  try {
    const body = requestBody()
    const lineNo = cursorLine()
    const lineVariants = variants.get(lineNo)
    const [result, vres] = await Promise.all([
      analyser(body, seq),
      lineVariants && lineVariants.length
        ? post('/api/variantes', { ...body, line: lineNo, candidates: candidatesFor(lineNo) })
        : Promise.resolve(null)
    ])
    if (seq !== requestSeq || view.state.doc.toString() !== docText) return // stale
    analysis = result.empty ? null : result
    docAnalyse = docText
    index = analysis ? buildIndex(analysis) : null
    variantScores = vres ? { line: lineNo, results: vres } : null
    apports = new Map()
    view.dispatch({ effects: refreshDecos.of(null) })
    if (mesureColonne === 'texte' && analysis) { mesureColonne = 'analyse'; mesurerColonne() }
    renderSidebar()
    // la durée de l'analyse : en développement seulement (data-duree, show.html.erb)
    const duree = $('#status').hasAttribute('data-duree') ? ` · ${Math.round(performance.now() - t0)} ms` : ''
    setStatus(analysis ? `${analysis.verses.length} vers · régime ${analysis.mode}${duree}` : '')
    if (recalerTexteSeul) { const f = recalerTexteSeul; recalerTexteSeul = null; requestAnimationFrame(() => requestAnimationFrame(() => f(3))) }
    chargerApport(cursorLine())
  } catch (err) {
    if (seq === requestSeq) setStatus('Erreur : ' + err.message, true)
  }
}

// Apport du vers (score du poème − score du poème sans lui) : un second score
// du poème entier, demandé après l'analyse pour ne pas la retarder, et gardé
// par ligne jusqu'à l'analyse suivante. Sans lui, le panneau du vers montre
// le reste ; une erreur ici n'en est pas une pour l'analyse.
async function chargerApport (lineNo) {
  if (texteSeul || !analysis || analysis.verses.length < 2 || apports.has(lineNo)) return
  if (!analysis.verses.some(v => v.line === lineNo)) return
  const seq = requestSeq
  const docText = view.state.doc.toString()
  try {
    const a = await post('/api/apport', requestBody({ line: lineNo }))
    if (seq !== requestSeq || view.state.doc.toString() !== docText) return // stale
    apports.set(lineNo, a)
    if (cursorLine() === lineNo) renderLine()
  } catch (err) {
    console.warn('apport du vers :', err.message)
  }
}

// Le curseur change de vers : son apport, et les scores de ses versions s'il
// en a. Le poème n'a pas changé : pas de nouvelle analyse.
let lineTimer = null
function scheduleLineUpdate (delay = 120) {
  clearTimeout(lineTimer)
  lineTimer = setTimeout(updateLine, delay)
}

async function updateLine () {
  if (texteSeul) return
  const lineNo = cursorLine()
  chargerApport(lineNo)
  const list = variants.get(lineNo)
  if (!analysis || !list || !list.length) return
  const seq = requestSeq
  const docText = view.state.doc.toString()
  try {
    const vres = await post('/api/variantes', requestBody({ line: lineNo, candidates: candidatesFor(lineNo) }))
    if (seq !== requestSeq || view.state.doc.toString() !== docText) return // stale
    variantScores = { line: lineNo, results: vres }
    if (cursorLine() === lineNo) renderLine()
  } catch (err) {
    if (seq === requestSeq) setStatus('Erreur : ' + err.message, true)
  }
}

function candidatesFor (lineNo) {
  const current = view.state.doc.line(lineNo + 1).text
  const list = variants.get(lineNo) || []
  return [current, ...list.filter(t => t !== current)]
}

function setStatus (text, error = false) {
  const el = $('#status'); el.textContent = text; el.classList.toggle('error', error)
}

// ---------------------------------------------------------------------------
// sidebar
// ---------------------------------------------------------------------------

const fmtScore = (x, calibrated) => x == null ? '—' : calibrated ? (x >= 0 ? '+' : '−') + Math.abs(x).toFixed(2) : x.toFixed(4)
const critValue = (c) => analysis.calibrated ? c.z : c.density

function deltaSpan (d, calibrated, digits) {
  if (d == null || !isFinite(d)) return ''
  const eps = calibrated ? 0.005 : 0.00005
  const cls = d > eps ? 'pos' : d < -eps ? 'neg' : ''
  const abs = Math.abs(d).toFixed(digits ?? (calibrated ? 2 : 4))
  const txt = (Number(abs) === 0 ? '±' : d >= 0 ? '+' : '−') + abs
  return `<span class="delta ${cls}">${txt}</span>`
}

// « miʁ↔ʁim » (syllabe inversée : les deux sens) -> /miʁ/ ↔ /ʁim/
const formLabel = (r) => r.form.split('↔').map(f => `/${f}/`).join(' ↔ ')

// Tout texte venu du poème, de l'utilisateur, du serveur ou du localStorage
// passe par esc() avant d'entrer dans un innerHTML (contenu et attributs).
const esc = (s) => String(s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]))

function renderSidebar () {
  renderScore()
  renderLine()
  renderReps()
  renderFrame()
  if (!$('#settings-view').hidden) {
    renderPreview()
    renderCalibrationChoices() // « Selon le régime (ici : …) »
    if (!settings.weights) renderWeights() // les défauts suivent le régime analysé
  }
}

// calibrations du serveur puis importées, sous la forme des réglages
function toutesCalibrations () {
  return [...calibrations, ...importees.map(c => ({
    key: c.key,
    label: c.label,
    corpus: 'importée, gardée dans ce navigateur',
    n: c.n,
    unit: 'poèmes',
    importee: true,
    stats: Object.fromEntries(Object.entries(c.stats).map(([k, st]) => [k, { label: CRIT_LABELS[k] || k, mean: st.moyenne, sd: st.ecart_type }]))
  }))]
}

const calLabel = (key) => key === 'none' ? 'aucune' : (toutesCalibrations().find(c => c.key === key) || { label: key }).label
// clé enregistrable dans les réglages : livrée, importée, auto ou aucune
const calibrationConnue = (key) => key === 'auto' || key === 'none' || toutesCalibrations().some(c => c.key === key)
// Libellé de la calibration employée : pour « auto », celle de la dernière
// analyse, suivie de « (auto) » si +marque+.
function calibrationEmployee (marque = true) {
  if (settings.calibration !== 'auto') return esc(calLabel(settings.calibration))
  const cle = analysis && analysis.calibration
  return (cle ? esc(calLabel(cle)) : '…') + (marque ? ' <span class="muted">(auto)</span>' : '')
}

// header summary of the analysis frame (links to the settings page)
function renderFrame () {
  const mode = settings.mode === 'auto' ? `${esc(analysis ? analysis.mode : '…')} <span class="muted">(auto)</span>` : esc(settings.mode)
  const p = poidsEffectifs()
  const w = Object.keys(CRIT_SHORT).map(k => Number(p[k] ?? 1).toFixed(1).replace(/\.0$/, '')).join('·') +
    (settings.weights ? '' : ' <span class="muted">(défaut)</span>')
  const reg = settings.registre === 'parle' ? ' <span class="muted">(parlé)</span>' : ''
  $('#frame').innerHTML = `régime <b>${mode}</b>${reg} · calibration <b>${calibrationEmployee()}</b> · poids <b>${w}</b>`
  const ouverts = location.hash === '#reglages'
  $('#frame').title = 'Cadre d\'analyse : ' + $('#frame').textContent + // le résumé peut être coupé
    (ouverts ? ' — revenir à l’éditeur' : ' — ouvrir les réglages')
}

function renderScore () {
  const scoreEl = $('#score'); const sub = $('#score-sub'); const crit = $('#criteria')
  // « Mémoriser ce score », puis « Remplacer par ce score » : grisé tant que
  // le poème a le score mémorisé (cliquer ne changerait rien)
  const bouton = $('#baseline-set')
  const inchange = !!(baseline && analysis && baselineComparable() && analysis.score === baseline.score &&
    analysis.criteria.every(c => critValue(c) === baseline.criteria[c.key]))
  bouton.textContent = baseline ? 'Remplacer par ce score' : 'Mémoriser ce score'
  // aria-disabled plutôt que disabled : le title (qui dit pourquoi) reste visible
  bouton.setAttribute('aria-disabled', String(!analysis || inchange))
  bouton.title = inchange
    ? 'C’est le score mémorisé : modifiez le poème, puis remplacez-le si vous voulez comparer à ce nouvel état'
    : baseline
      ? 'Mémoriser le score actuel à la place de l’ancien : la suite se compare à lui'
      : 'Mémorise le score actuel du poème : vos modifications et les versions d’un vers se comparent ensuite à lui'
  $('#baseline-clear').hidden = !baseline
  if (!analysis) { scoreEl.textContent = '—'; sub.textContent = ''; crit.innerHTML = ''; $('#vue-score').textContent = ''; return }
  const cal = analysis.calibrated
  $('#vue-score').textContent = fmtScore(analysis.score, cal) + (cal ? ' σ' : '')
  const comparable = baselineComparable()
  scoreEl.innerHTML = fmtScore(analysis.score, cal) + (cal ? '<span class="muted" style="font-size:16px"> σ</span>' : '')
  sub.innerHTML = (cal ? `σ vs corpus ${calibrationEmployee()}` : 'densité brute (sans calibration)') +
    (analysis.percentile != null ? ` · <b>plus dense que ${Math.round(analysis.percentile)} %</b> de ses poèmes` : '') +
    (comparable ? ` · vs mémorisé ${deltaSpan(analysis.score - baseline.score, cal)}` : baseline ? ' · <span title="score mémorisé avec d\'autres réglages">score mémorisé non comparable</span>' : '')
  crit.innerHTML = criteriaRows(comparable)
}

// Rang centile d'un critère dans le corpus de calibration (null sans
// calibration, ou avec une calibration sans centiles : antérieure à claudel 0.6).
const centiles = () => analysis.calibrated && analysis.criteria.every(c => c.percentile != null)

function criteriaRows (comparable) {
  if (centiles()) return criteriaRowsCentiles(comparable)
  const cal = analysis.calibrated
  return analysis.criteria.map(c => {
    const v = critValue(c)
    let fill
    if (cal) {
      const x = Math.max(-2.5, Math.min(2.5, v)) / 2.5 * 50
      fill = x >= 0 ? `left:50%;width:${x}%` : `left:${50 + x}%;width:${-x}%`
    } else {
      fill = `left:0;width:${Math.min(100, v / 0.3 * 100)}%`
    }
    let base = ''
    if (comparable && baseline.criteria[c.key] != null) {
      const b = baseline.criteria[c.key]
      const pos = cal ? 50 + Math.max(-2.5, Math.min(2.5, b)) / 2.5 * 50 : Math.min(100, b / 0.3 * 100)
      base = `<div class="base" style="left:calc(${pos}% - 1px)" title="score mémorisé"></div>`
    }
    const w = Number(c.weight ?? 1)
    return `<div class="crit" title="brut ${c.raw.toFixed(2)} · densité ${c.density.toFixed(4)}${c.z != null ? ' · z ' + c.z.toFixed(2) : ''}">
      <div class="crit-name">${esc(c.label)}${w !== 1 ? ` <span class="wt">×${w.toFixed(1)}</span>` : ''}</div>
      <div class="crit-val">${fmtScore(v, cal)} ${comparable ? deltaSpan(v - baseline.criteria[c.key], cal) : ''}</div>
      <div class="crit-bar">${cal ? '<div class="zero"></div>' : ''}<div class="fill" style="${fill}"></div>${base}</div>
    </div>`
  }).join('')
}

// Critères lus en centiles : « 85 % » = plus dense que 85 % des poèmes du
// corpus. Le z reste dans l'infobulle (c'est lui qui entre dans le score).
function criteriaRowsCentiles (comparable) {
  const bases = comparable && baseline.percentiles
  return analysis.criteria.map(c => {
    const p = c.percentile
    const b = bases ? bases[c.key] : null
    const base = b != null ? `<div class="base" style="left:calc(${b}% - 1px)" title="score mémorisé : ${Math.round(b)} %"></div>` : ''
    const w = Number(c.weight ?? 1)
    const title = `plus dense que ${p.toFixed(1)} % des poèmes du corpus · z ${c.z.toFixed(2)} · brut ${c.raw.toFixed(2)} · densité ${c.density.toFixed(4)}`
    return `<div class="crit" title="${esc(title)}">
      <div class="crit-name">${esc(c.label)}${w !== 1 ? ` <span class="wt">×${w.toFixed(1)}</span>` : ''}</div>
      <div class="crit-val">${Math.round(p)} % ${b != null ? deltaSpan(p - b, true, 0) : ''}</div>
      <div class="crit-bar"><div class="zero" title="médiane du corpus"></div><div class="fill" style="left:0;width:${p}%"></div>${base}</div>
    </div>`
  }).join('')
}

// Lecture marquée d'un vers (comme Analyse#notation_temps de scansion), avec
// l'accent de la syllabe +accent+ et la fin de groupe après la syllabe +coupe+
// basculés : c'est ce qu'envoie un clic sur la ligne phonétique.
function lectureBasculee (v, quoi = {}) {
  if (analysis.diction) return lectureBasculeeDiction(v, quoi)
  const { accent = -1, coupe = -1 } = quoi
  const n = v.syllables.length
  return v.syllables.map((s, i) => {
    const accentuee = !!s.stress !== (i === accent)
    const fin = i < n - 1 && (!!s.group_end !== (i === coupe))
    return (accentuee ? 'ˈ' : '') + s.text + (fin ? ' |' : '')
  }).join('-')
}

// Essai des accents de diction : la syllabe +accent+ bascule son accent de
// diction (ˌ). Les accents de groupe suivent les groupes : la lecture ne
// marque que le dernier (ˈ), pour rester une lecture marquée, et scansion
// replace les autres. Un clic sur ce dernier ˈ en fait un ˌ : un dernier
// groupe de mots fonctionnels (« |-ˌle », enjambant) n'a alors plus
// d'accent de groupe dans le vers ; ailleurs, scansion remet le ˈ.
function lectureBasculeeDiction (v, { accent = -1, coupe = -1 } = {}) {
  const n = v.syllables.length
  const dernier = v.syllables.map(s => s.stress).lastIndexOf('phrase')
  return v.syllables.map((s, i) => {
    const diction = (s.stress === 'diction') !== (i === accent)
    const marque = i === dernier ? (i === accent ? 'ˌ' : 'ˈ') : diction ? 'ˌ' : ''
    const fin = i < n - 1 && (!!s.group_end !== (i === coupe))
    return marque + s.text + (fin ? ' |' : '')
  }).join('-')
}

function basculerSurLaLigne (vi, quoi) {
  const v = analysis && analysis.verses[vi]
  if (!v || v.line >= view.state.doc.lines) return
  const texte = view.state.doc.line(v.line + 1).text.trim()
  imposerLecture(texte, lectureBasculee(v, quoi))
}

function imposerLecture (texte, lecture) {
  lecture = lecture && lecture.normalize('NFC')
  if (!texte) return
  if (lecture && lecture.trim()) transcriptions[texte] = lecture.trim(); else delete transcriptions[texte]
  marquerModifie()
  store.set('transcriptions', transcriptions)
  scheduleAnalysis(0)
}

// Part d'un vers dans les échos, rimes et motifs du poème (Claudel.par_vers) :
// chaque paire compte pour moitié à chacun de ses deux vers.
function apportsDuPoeme () {
  const vs = analysis ? analysis.verses.filter(v => v.apport) : []
  const total = vs.reduce((t, v) => t + Math.max(0, v.apport.value), 0)
  const max = vs.reduce((m, v) => Math.max(m, v.apport.value), 0)
  const parCritere = {}
  for (const v of vs) for (const [k, x] of Object.entries(v.apport.criteria)) parCritere[k] = (parCritere[k] || 0) + x
  return { total, max, parCritere }
}

function titreApport (v, tot) {
  const part = tot.total > 0 ? Math.round(v.apport.value / tot.total * 100) : 0
  const crits = analysis.criteria.map(c => {
    const t = tot.parCritere[c.key] || 0
    return `${c.label} : ${t > 0 ? Math.round(v.apport.criteria[c.key] / t * 100) : 0} %`
  })
  return `Ce vers porte ${part} % de ce qui fait le score (échos et rimes partagés avec l'autre vers, ` +
    `insistances et motifs rythmiques entre leurs vers)\n${crits.join('\n')}`
}

function partDuVers (v) {
  if (!v.apport) return ''
  const tot = apportsDuPoeme()
  const part = tot.total > 0 ? Math.round(v.apport.value / tot.total * 100) : 0
  return `<span title="${esc(titreApport(v, tot))}">part <b>${part} %</b></span>`
}

// ↑/↓ de « Vers courant » : le vers analysé avant ou après le curseur ; le
// curseur s'y place (et le poème défile jusqu'à lui), renderLine suit
// (updateListener)
function versVoisin (sens) {
  if (!analysis) return null
  const ln = cursorLine()
  const vers = sens < 0 ? analysis.verses.filter(x => x.line < ln).at(-1) : analysis.verses.find(x => x.line > ln)
  return vers ? vers.line : null
}

function allerAuVers (sens) {
  const ln = versVoisin(sens)
  if (ln == null || ln >= view.state.doc.lines) return
  const pos = view.state.doc.line(ln + 1).from
  view.dispatch({ selection: { anchor: pos }, effects: EditorView.scrollIntoView(pos, { y: 'nearest', yMargin: 80 }) })
}

function renderLine () {
  const info = $('#line-info'); const vbox = $('#variants'); const title = $('#line-title')
  const lineNo = cursorLine()
  const v = analysis && analysis.verses.find(x => x.line === lineNo)
  $('#vers-precedent').disabled = versVoisin(-1) == null
  $('#vers-suivant').disabled = versVoisin(1) == null
  const cal = analysis && analysis.calibrated
  if (!v) {
    title.textContent = 'Vers courant'
    info.innerHTML = 'Placez le curseur sur un vers.'
  } else {
    const f = apports.get(lineNo) || null
    title.textContent = `Vers ${analysis.verses.indexOf(v) + 1}`
    // le vers lui-même, cité (sur petit écran, le poème n'est pas visible)
    const texte = view.state.doc.line(lineNo + 1).text.trim()
    info.innerHTML = `<div class="vers-cite">${esc(texte)}</div><div class="stats">
        <span><b>${esc(v.count)}</b> syll.</span>
        <span title="tailles des mesures, d’un accent au suivant${v.mesures_diction ? ' ; entre parenthèses, une mesure coupée par un accent de diction ˌ' : ''}">mesures <b>${esc(mesuresTexte(v, ' + '))}</b></span>
        <span${v.mesures_diction ? ' title="accents de diction ˌ compris, au poids qu’ils ont dans le score"' : ''}>rég. <b>${esc(regularite(v))}</b></span>
        ${partDuVers(v)}
        ${f ? `<span title="score du poème − score du poème sans ce vers${'\n'}${esc(analysis.criteria.map(c => `${c.label} : ${fmtScore(f.criteria[c.key], cal)}`).join('\n'))}">apport ${deltaSpan(f.delta, cal)}</span>` : ''}
      </div>` + (v.avertissements.length ? `<div class="warn">⚠ ${esc(v.avertissements.join(' · '))}</div>` : '')
  }

  const list = variants.get(lineNo) || []
  const current = lineNo < view.state.doc.lines ? view.state.doc.line(lineNo + 1).text : ''
  if (!list.filter(t => t !== current).length) {
    vbox.innerHTML = `<div class="wb-empty muted small">${current.trim()
      ? 'Aucune autre version de ce vers. Écrivez-en une ci-dessus : son score pour le poème entier s\'affiche ici, comparé au poème actuel et au score mémorisé.'
      : ''}</div>`
    return
  }
  const res = variantScores && variantScores.line === lineNo ? variantScores.results : null
  const resOf = (text) => res && res.find(x => x.text === text && !x.empty)
  const curRes = resOf(current)
  const comparable = baselineComparable()
  const others = list.filter(t => t !== current)
  if (res) others.sort((x, y) => ((resOf(y) || {}).score ?? -Infinity) - ((resOf(x) || {}).score ?? -Infinity))
  const rows = [current, ...others]
  const scored = rows.map(resOf).filter(Boolean)
  const best = scored.length > 1 ? Math.max(...scored.map(r => r.score)) : null
  const scale = Math.max(cal ? 0.25 : 0.005, ...scored.map(r => curRes ? Math.abs(r.score - curRes.score) : 0))
  vbox.innerHTML = `<div class="vtable-head"><span>version · score du poème avec elle</span><span>vs actuel</span><span>vs mémorisé</span></div>` +
    rows.map(text => {
      const r = resOf(text)
      const isCur = text === current
      const d = r && curRes ? r.score - curRes.score : null
      let bar = ''
      if (d != null && !isCur) {
        const x = Math.min(1, Math.abs(d) / scale) * 50
        bar = `<div class="v-bar"><div class="mid"></div><div class="fill ${d >= 0 ? 'pos' : 'neg'}" style="${d >= 0 ? `left:50%;width:${x}%` : `left:${50 - x}%;width:${x}%`}"></div></div>`
      }
      const crits = r && curRes && !isCur
        ? analysis.criteria.map(c => `<span class="crit-d" title="${esc(c.label)} : écart du critère vs actuel (avant pondération)">${CRIT_SHORT[c.key] || esc(c.label)} ${deltaSpan(r.criteria[c.key] - curRes.criteria[c.key], cal) || '='}</span>`).join('')
        : ''
      return `<div class="variant ${isCur ? 'current' : ''} ${r && best != null && r.score === best ? 'best' : ''}" ${isCur ? '' : `data-use="${esc(text)}" title="Cliquer pour mettre cette version dans le poème"`}>
        <div class="v-row">
          <div class="v-text">${esc(text.trim() || '(vide)')}</div>
          <div class="v-cell">${isCur ? '<span class="muted small">actuel</span>' : d != null ? deltaSpan(d, cal) : '<span class="muted">…</span>'}</div>
          <div class="v-cell">${r && comparable ? deltaSpan(r.score - baseline.score, cal) : '<span class="muted small">—</span>'}</div>
        </div>
        ${bar}
        <div class="v-meta">
          <span class="v-score" title="score du poème entier avec cette version">${r ? fmtScore(r.score, cal) + (cal ? ' σ' : '') : '…'}</span>
          ${r && curRes && r.calibration && r.calibration !== curRes.calibration ? `<span class="warn" title="Avec cette version, le poème change de régime : son score se lit contre un autre corpus">vs ${esc(calLabel(r.calibration))}</span>` : ''}
          ${r && r.syllables ? `<span>${esc(r.syllables)} syll. · ${esc((r.signature || []).join('+'))}</span>` : ''}
          ${crits}
          <span class="v-actions">
            ${isCur ? (list.includes(text) ? '' : '<span class="small" title="sera gardé dès qu\'une autre version prend sa place">non gardé</span>') : '<button type="button" class="use" title="Mettre cette version dans le poème">utiliser</button>'}
            ${list.includes(text) ? `<button type="button" data-drop="${esc(text)}" title="Oublier cette version">×</button>` : ''}
          </span>
        </div>
      </div>`
    }).join('')
}

// settings page: the poem's score in the current frame
function renderPreview () {
  const box = $('#preview')
  $('#mode-detected').textContent = analysis ? ` (ici : ${analysis.mode})` : ''
  if (!analysis) { box.innerHTML = '<span class="muted">Le poème est vide.</span>'; return }
  const cal = analysis.calibrated
  const comparable = baselineComparable()
  box.innerHTML = `<div class="preview-score">
      <span class="score">${fmtScore(analysis.score, cal)}${cal ? '<span class="muted" style="font-size:16px"> σ</span>' : ''}</span>
      <span class="muted">${analysis.verses.length} vers · régime ${esc(analysis.mode)} · ${cal ? 'σ vs corpus ' + calibrationEmployee() : 'densités brutes'}</span>
      ${baseline ? (comparable ? `<span>vs mémorisé ${deltaSpan(analysis.score - baseline.score, cal)}</span>` : '<span class="muted small">Le score a été mémorisé avec d\'autres réglages : il ne se compare plus. Remplacez-le par le score actuel pour comparer à nouveau.</span>') : ''}
    </div>${criteriaRows(comparable)}`
}

function renderReps () {
  const box = $('#reps')
  document.querySelectorAll('.tab').forEach(t => {
    t.classList.toggle('active', t.dataset.tab === settings.tab)
    t.setAttribute('aria-selected', String(t.dataset.tab === settings.tab))
  })
  if (!index) { box.innerHTML = ''; return }
  if (settings.tab === 'rythme') { box.innerHTML = rythmeHtml(); return }
  const list = settings.tab === 'sons' ? index.reps : index.rhymes
  const keys = settings.tab === 'sons' ? ['echos', 'insistances'] : ['rimes']
  const crits = analysis.criteria.filter(c => keys.includes(c.key))
  const crit = crits.length ? { raw: crits.reduce((s, c) => s + c.raw, 0) } : null
  if (!list.length) { box.innerHTML = '<span class="muted small">Aucune répétition.</span>'; return }
  const words = (r) => r.occurrences.map(o => o.word)
  box.innerHTML = list.map(r => {
    const share = crit && crit.raw > 0 ? Math.round(r.total / crit.raw * 100) : 0
    const tag = settings.tab === 'sons' ? typeLabel(r) : [...new Set(r.occurrences.map(o => POSITION_LABELS[o.klass] || o.klass))].join(', ')
    const pairs = r.pairs.map(p => {
      const a = r.occurrences[p.a]; const b = r.occurrences[p.b]
      const dist = settings.tab === 'sons' ? `d=${p.distance} phones` : `Δ ${p.ecart_vers} vers`
      const extra = p.facteur_mot != null && p.facteur_mot < 1 ? ' · même mot ×' + p.facteur_mot : ''
      return `<div>v${a.verse + 1} « ${esc(a.word ?? '?')} » → v${b.verse + 1} « ${esc(b.word ?? '?')} » · ${esc(dist + extra)} · ${p.contribution.toFixed(3)}</div>`
    }).join('')
    return `<details class="rep ${pinnedRep === r.id ? 'pinned' : ''}" data-rep="${esc(r.id)}">
      <summary>
        <span class="swatch" style="background:${r.color ? (settings.tab === 'sons' ? r.color : tint(r.color, 45)) : 'transparent'}"></span>
        <span class="form">${esc(formLabel(r))}</span>
        <span class="tag" title="${esc(words(r).join(', '))}">${esc(tag)} ×${r.occurrences.length}</span>
        <span class="tot" title="contribution au score brut du critère">${r.total.toFixed(2)} <span class="muted">${share}%</span></span>
      </summary>
      <div class="pairs">${pairs}</div>
    </details>`
  }).join('')
}

// Onglet Rythme : motifs du critère « motifs rythmiques » (vers aux mesures
// de même taille, signature dominante reprise), puis la signature de chaque vers.
function rythmeHtml () {
  const motifs = index.rhythm
  const crit = analysis.criteria.find(c => c.key === 'motifs_rythmiques')
  const vers = (vi) => `v${vi + 1} « ${esc(texteDuVers(analysis.verses[vi]))} »`
  const items = motifs.map(m => {
    const share = crit && crit.raw > 0 ? Math.round(m.total / crit.raw * 100) : 0
    const tag = (m.type === 'recurrence'
      ? `signature reprise dans ${m.verses.length} vers`
      : `vers régulier (régularité ${m.value})`) + (m.diction ? ', mesures avec ˌ' : '')
    const titre = m.type === 'recurrence'
      ? `la signature la plus fréquente du poème : +1 par vers au-delà du premier`
      : `mesures de même taille dans le vers : +1 par taille répétée, +1 par paire voisine égale`
    return `<details class="rep ${pinnedRep === m.id ? 'pinned' : ''}" data-rep="${esc(m.id)}">
      <summary title="${esc(titre)}">
        <span class="swatch"></span>
        <span class="form">${esc(m.signature.join('+'))}</span>
        <span class="tag">${esc(tag)}</span>
        <span class="tot" title="contribution au score brut du critère">${m.total.toFixed(2)} <span class="muted">${share}%</span></span>
      </summary>
      <div class="pairs">${m.verses.map(vi => `<div>${vers(vi)}</div>`).join('')}</div>
    </details>`
  }).join('')
  const sigs = analysis.verses.map((v, vi) => `<span title="${esc(texteDuVers(v))}">v${vi + 1} <b>${esc(v.signature.join('+') || '—')}</b></span>`).join(' · ')
  return (items || '<span class="muted small">Aucun motif : aucun vers n’a deux mesures de même taille, aucune signature ne revient.</span>') +
    `<div class="signatures small muted">Mesures de chaque vers (syllabes, d’un accent au suivant) : ${sigs}</div>`
}

// highlight every occurrence of one repetition (text + phonetic layers)
function updateHot () {
  const id = pinnedRep || hotRep
  // l'identifiant entre dans une règle CSS : seulement « g12 », « r3 » ou « m0 »
  const rep = id && /^[grm]\d+$/.test(id) && index && index.byId.get(id)
  const color = rep ? (rep.color || 'var(--accent)') : null
  $('#hot-style').textContent = rep
    ? `.r-${id} { background-color: ${tint(color, 38)} !important; outline: 1.5px solid ${color}; outline-offset: 1px; }`
    : ''
  document.querySelectorAll('.rep').forEach(el => el.classList.toggle('pinned', el.dataset.rep === pinnedRep))
}

// ---------------------------------------------------------------------------
// variants
// ---------------------------------------------------------------------------

function saveVariants () { store.set('variants', Object.fromEntries(variants)); marquerModifie(); majGouttiereVersions() }

// Sur téléphone, la gouttière des versions ne prend de place que si un vers
// en a gardé (application.css : #editor.sans-versions) ; un poème neuf
// commence ainsi juste après la barre d'apport
function majGouttiereVersions () {
  const doc = view.state.doc
  const avec = [...variants].some(([n, liste]) => n < doc.lines && liste.some(t => t !== doc.line(n + 1).text))
  $('#editor').classList.toggle('sans-versions', !avec)
}

function keepVariant () {
  const lineNo = cursorLine()
  addVariant(lineNo, view.state.doc.line(lineNo + 1).text)
  return true
}

function useVariant (text) {
  const line = view.state.doc.line(cursorLine() + 1)
  const current = line.text
  const lineNo = line.number - 1
  const list = variants.get(lineNo) || []
  if (!list.includes(current) && current.trim()) { list.push(current); variants.set(lineNo, list); saveVariants() } // never lose the replaced version
  view.dispatch({ changes: { from: line.from, to: line.to, insert: text }, selection: { anchor: line.from + text.length } })
  rendreFocus()
}

// Alt+↑/↓: put the previous/next kept version of the current line in the poem.
function cycleVariant (step) {
  const lineNo = cursorLine()
  const current = view.state.doc.line(lineNo + 1).text
  const list = variants.get(lineNo) || []
  const others = list.filter(t => t !== current)
  if (!others.length) return false
  const all = list.includes(current) ? list : [...list, current]
  const i = all.indexOf(current)
  useVariant(all[(i + step + all.length) % all.length])
  return true
}

function addVariant (lineNo, text) {
  if (!text.trim()) return
  const list = variants.get(lineNo) || []
  if (!list.includes(text)) list.push(text)
  variants.set(lineNo, list)
  saveVariants()
  renderLine()
  view.dispatch({ effects: refreshDecos.of(null) })
  scheduleAnalysis(0)
}

// Keep variants attached to their line when lines are inserted/removed above.
function remapVariants (update) {
  if (!variants.size) return
  const next = new Map()
  for (const [lineNo, list] of variants) {
    if (lineNo + 1 > update.startState.doc.lines) continue
    const old = update.startState.doc.line(lineNo + 1)
    const from = update.changes.mapPos(old.from, -1)
    const to = update.changes.mapPos(old.to, 1)
    if (to < from) continue
    const n = update.state.doc.lineAt(from).number - 1
    const merged = next.get(n) || []
    for (const t of list) if (!merged.includes(t)) merged.push(t)
    next.set(n, merged)
  }
  variants = next
  saveVariants()
}

// ---------------------------------------------------------------------------
// editor
// ---------------------------------------------------------------------------

let lastCursorLine = -1

// Accents en forme composée (NFC) : un « é » collé depuis certains logiciels
// arrive en « e » + accent combinant, que le serveur refuse. Remplace les
// lignes concernées ; vrai si une correction est en route.
function normaliserNFC (state) {
  const changes = []
  for (let n = 1; n <= state.doc.lines; n++) {
    const line = state.doc.line(n)
    const nfc = line.text.normalize('NFC')
    if (nfc !== line.text) changes.push({ from: line.from, to: line.to, insert: nfc })
  }
  if (!changes.length) return false
  setTimeout(() => view.dispatch({ changes }), 0) // pas de dispatch pendant une mise à jour
  return true
}

const view = new EditorView({
  parent: $('#editor'),
  state: EditorState.create({
    // première visite : page blanche (le menu Exemples propose des poèmes)
    doc: store.get('doc', ''),
    extensions: [
      // CodeMirror injecte ses feuilles de style : elles portent le nonce de
      // la CSP (style-src-elem n'accepte pas de style en ligne sans lui)
      EditorView.cspNonce.of(metaContent('csp-nonce')),
      history(),
      drawSelection(),
      highlightActiveLine(),
      EditorView.lineWrapping,
      EditorView.theme({ '.cm-scroller': { fontFamily: 'var(--serif)', lineHeight: '1.55' } }),
      placeholder('Écrivez votre poème ici — un vers par ligne :)'),
      keymap.of([{ key: 'Alt-l', run: lectureDuVersCourant }, { key: 'Alt-t', run: () => { basculerTexteSeul(); return true } }, { key: 'Alt-Enter', run: keepVariant }, { key: 'Alt-ArrowUp', run: () => cycleVariant(-1) }, { key: 'Alt-ArrowDown', run: () => cycleVariant(1) }, ...defaultKeymap, ...historyKeymap]),
      decoField,
      ipaLayer,
      apportGutter,
      versionsGutter,
      EditorView.updateListener.of(update => {
        if (update.docChanged) {
          if (edition) { edition = null; generation++ } // le vers a pu changer : sa lecture ne vaut plus
          marquerModifie()
          normaliserNFC(update.state) // corrige au tour suivant ; l'analyse est retardée
          remapVariants(update)
          majGouttiereVersions()
          store.set('doc', update.state.doc.toString())
          if (!ligneVideSeule) scheduleAnalysis()
        }
        // Annuler un vers tapé sur la ligne ouverte la laisse vide : elle
        // redevient une ligne ouverte (elle part quand on la quitte)
        if (update.docChanged && update.transactions.some(tr => tr.isUserEvent('undo')) &&
            update.state.doc.lines > 1 && update.state.doc.line(update.state.doc.lines).text === '' &&
            update.startState.doc.line(update.startState.doc.lines).text !== '') ligneOuverte = true
        if (ligneOuverte && (update.selectionSet || update.docChanged)) suivreLigneOuverte(update.state)
        if (update.selectionSet || update.docChanged || update.focusChanged) majNouveauVers(update.state)
        if (update.selectionSet || update.docChanged) {
          const ln = update.state.doc.lineAt(update.state.selection.main.head).number - 1
          if (ln !== lastCursorLine) {
            lastCursorLine = ln
            $('#try-input').value = ''
            if (!update.docChanged) { renderLine(); scheduleLineUpdate(120) } // line contribution + variants
          }
        }
      })
    ]
  })
})
majGouttiereVersions()

// ---------------------------------------------------------------------------
// controls
// ---------------------------------------------------------------------------

function redraw () {
  if (analysis) index = buildIndex(analysis)
  view.dispatch({ effects: refreshDecos.of(null) })
  renderReps(); updateHot()
}

// ---- texte seul ----------------------------------------------------------

// Pose l'état à l'écran (classe du corps, bouton). Le haut de la fenêtre
// garde la même ligne du poème : la ligne phonétique qui apparaît ou
// disparaît change la hauteur de chaque vers.
function appliquerTexteSeul () {
  document.body.classList.toggle('texte-seul', texteSeul)
  const b = $('#texte-seul')
  b.setAttribute('aria-pressed', String(texteSeul))
  b.title = texteSeul ? 'Revenir à l’analyse (Alt+T)' : 'Voir le poème seul, sans marques ni analyse (Alt+T)'
}

// ---- écrans tactiles et petits écrans -----------------------------------

// Sur un écran tactile, donner le focus au poème après un clic ailleurs
// (exemple, version, dialogue…) ouvrirait le clavier : on le laisse.
const ecranTactile = window.matchMedia('(pointer: coarse)')
function rendreFocus () { if (!ecranTactile.matches) view.focus() }

// Jusqu'à 900px de large, le poème et l'analyse ne tiennent pas côte à côte :
// la barre #vues montre l'un ou l'autre (CSS : body.vue-analyse). Au-delà,
// la classe est sans effet. Pas gardé : on revient toujours au poème.
function montrerVue (analyse) {
  document.body.classList.toggle('vue-analyse', analyse)
  for (const b of document.querySelectorAll('#vues button')) {
    b.setAttribute('aria-pressed', String((b.dataset.vue === 'analyse') === analyse))
  }
  if (!analyse) {
    // l'éditeur était masqué : CodeMirror remesure, et le vers courant revient en vue
    view.requestMeasure()
    view.dispatch({ effects: EditorView.scrollIntoView(view.state.selection.main.head, { y: 'center' }) })
  }
}

// ---- largeur de la colonne du poème (au-delà de 900px) -------------------

// Un poème chargé (exemple, fichier ouvert) ne reste pas collé à gauche d'une
// colonne de 820px : la colonne (#editor, centrée) prend la largeur de son
// plus long vers, mesurée au canevas dans la police du poème, ou de sa plus
// longue ligne phonétique si elle est plus large, plus gouttières et marges.
// Calculée au chargement seulement : rien ne bouge pendant la frappe (un vers
// devenu trop long passe à la ligne). Un poème qu'on écrit (Nouveau) garde
// la colonne de 820px. Gardée dans ce navigateur (colonnePoeme) et avec le
// poème mis de côté. CSS : --largeur-poeme dans le bloc min-width: 901px.
const LARGEUR_POEME = { min: 460, max: 820 }
const canevas = document.createElement('canvas').getContext('2d')
let largeurPoeme = store.get('colonnePoeme', null) // null : 820px
// Mesure à faire : 'texte' au chargement, puis 'analyse' (la ligne
// phonétique n'existe qu'avec la première analyse du poème chargé)
let mesureColonne = null

function poserColonne (largeur) {
  largeurPoeme = largeur
  store.set('colonnePoeme', largeur)
  const editeur = $('#editor')
  if (largeur) editeur.style.setProperty('--largeur-poeme', largeur + 'px')
  else editeur.style.removeProperty('--largeur-poeme')
}

// Plus longue ligne phonétique de l'analyse, construite hors écran.
function largeurPhonetique () {
  if (!analysis || !settings.layers.ipa) return 0
  const boite = document.createElement('div')
  Object.assign(boite.style, { position: 'absolute', left: '-10000px', top: '0', visibility: 'hidden' })
  document.body.append(boite)
  analysis.verses.forEach((_v, vi) => {
    const el = renderIpa(vi)
    Object.assign(el.style, { position: 'static', width: 'max-content' })
    boite.append(el)
  })
  let max = 0
  for (const el of boite.children) max = Math.max(max, el.getBoundingClientRect().width)
  boite.remove()
  return max
}

// Fait la mesure en attente, si l'éditeur est visible en largeur de bureau
// (sinon elle attend : réglages, vue Analyse, petit écran).
function mesurerColonne () {
  if (!mesureColonne || window.innerWidth <= 900 || !view.contentDOM.clientWidth) return
  const contenu = view.contentDOM
  const st = getComputedStyle(contenu)
  canevas.font = `${st.fontSize} ${st.fontFamily}`
  let plusLong = 0
  for (const ligne of view.state.doc.iterLines()) plusLong = Math.max(plusLong, canevas.measureText(ligne).width)
  // marques de groupes (|, ‖) ajoutées au texte : une marge, pas un compte
  const texte = plusLong * 1.05 + 2 * parseFloat(st.fontSize)
  // la ligne phonétique est posée à 2px du bord, sur la largeur moins 4px
  const phonetique = mesureColonne === 'analyse' ? largeurPhonetique() + 8 : 0
  const autour = $('#editor').getBoundingClientRect().width - contenu.clientWidth
  poserColonne(Math.round(Math.min(LARGEUR_POEME.max, Math.max(LARGEUR_POEME.min, Math.max(texte, phonetique) + autour))))
  if (mesureColonne === 'analyse') mesureColonne = null
}

// ---- nouveau vers d'un clic sous le poème --------------------------------

// Un clic sous le dernier vers (zone .nouveau-vers, ou plus bas dans le
// panneau) ouvre une ligne vide à la fin du poème, curseur dessus, au lieu
// d'avoir à se placer en fin de dernier vers et taper Entrée. Seulement si
// c'est utile (nouveauVersUtile) : pas sous une ligne vide, ni quand le
// curseur est déjà au bout du dernier vers (Entrée suffit). Laissée vide
// (curseur ailleurs, éditeur quitté), elle disparaît. Ouvrir ou retirer
// cette ligne ne compte pas comme une modification et ne relance pas
// l'analyse (ligneVideSeule).
let ligneOuverte = false // la dernière ligne est la ligne vide ouverte ainsi
let ligneVideSeule = false // vrai pendant l'ajout ou le retrait de cette ligne
let zoneNouveauVers = null

function nouveauVersUtile (state = view.state) {
  const doc = state.doc
  if (doc.line(doc.lines).text.trim() === '') return false
  const sel = state.selection.main
  return !(view.hasFocus && sel.empty && sel.head === doc.length)
}

// la zone n'est proposée (survol, curseur texte) que si un clic y sert
function majNouveauVers (state) {
  zoneNouveauVers?.classList.toggle('inutile', !nouveauVersUtile(state))
}

function changerSansAnalyse (spec) {
  chargement = true; ligneVideSeule = true
  // hors de l'historique : Annuler ne rouvre pas une ligne vide
  try { view.dispatch({ ...spec, annotations: Transaction.addToHistory.of(false) }) } finally { chargement = false; ligneVideSeule = false }
}

function ouvrirNouveauVers () {
  const fin = view.state.doc.length
  changerSansAnalyse({ changes: { from: fin, insert: '\n' }, selection: { anchor: fin + 1 }, scrollIntoView: true })
  ligneOuverte = true
  view.focus()
}

// Après chaque changement : un vers tapé sur la ligne la garde ; quittée
// vide, elle est retirée (au tour suivant : pas de dispatch pendant une mise
// à jour).
function suivreLigneOuverte (state) {
  const derniere = state.doc.line(state.doc.lines)
  if (derniere.text !== '' || state.doc.lines < 2) { ligneOuverte = false; return }
  if (state.selection.main.head < derniere.from) setTimeout(fermerLigneOuverte)
}

function fermerLigneOuverte () {
  if (!ligneOuverte) return
  ligneOuverte = false
  const doc = view.state.doc
  const derniere = doc.line(doc.lines)
  if (derniere.text !== '' || doc.lines < 2) return
  const sel = Math.min(view.state.selection.main.head, derniere.from - 1)
  changerSansAnalyse({ changes: { from: derniere.from - 1, to: derniere.to }, selection: { anchor: sel } })
}

function initNouveauVers () {
  const zone = zoneNouveauVers = document.createElement('div')
  zone.className = 'nouveau-vers'
  zone.textContent = '+ nouveau vers'
  zone.title = 'Ajouter un vers à la fin du poème'
  $('#editor').append(zone)
  // aligné sur le début des vers (après les gouttières)
  const aligner = () => { zone.style.paddingLeft = Math.max(0, view.contentDOM.getBoundingClientRect().left - zone.getBoundingClientRect().left + 2) + 'px' }
  zone.addEventListener('mouseenter', aligner)
  // un clic n'importe où sous le poème, dans le panneau de l'éditeur
  $('.editor-pane').addEventListener('mousedown', e => {
    if (e.button !== 0 || e.target.closest('.cm-editor, .retour, .status, button, input')) return
    if (e.clientY < view.dom.getBoundingClientRect().bottom) return
    e.preventDefault() // le focus va au poème (ou y reste), pas au panneau
    if (!nouveauVersUtile()) return
    aligner()
    ouvrirNouveauVers()
  })
  majNouveauVers(view.state)
  view.contentDOM.addEventListener('blur', () => setTimeout(() => { if (!view.hasFocus) fermerLigneOuverte() }))
}

let recalerTexteSeul = null // (reste) => void, après la prochaine analyse

function basculerTexteSeul () {
  // le premier vers qui commence sous la barre collante du haut de
  // l'éditeur (celui d'au-dessus n'y montre que sa ligne phonétique)
  const barre = $('.retour').getBoundingClientRect()
  const h = Math.max(0, barre.bottom - view.documentTop)
  const bloc = view.lineBlockAtHeight(h)
  const haut = bloc.top < h - 4 && bloc.to < view.state.doc.length ? bloc.to + 1 : bloc.from
  texteSeul = !texteSeul
  store.set('texteSeul', texteSeul)
  // petit écran, vue Analyse : revenir au poème (montrerVue fait défiler
  // jusqu'au curseur, ce qui défait le défilement posé plus bas)
  if (texteSeul && document.body.classList.contains('vue-analyse')) montrerVue(false)
  appliquerTexteSeul()
  if (texteSeul) {
    clearTimeout(timer); clearTimeout(lineTimer)
    requestSeq++ // une réponse en route ne s'applique plus
    edition = null
    setStatus('')
  } else if (analysis && docAnalyse !== view.state.doc.toString()) {
    // le poème a changé pendant le texte seul : rien de l'ancienne analyse
    // à l'écran en attendant la nouvelle
    analysis = null; index = null; apports = new Map(); variantScores = null
  }
  view.dispatch({ effects: refreshDecos.of(null) })
  // ce vers revient juste sous la barre, avec un peu d'air ; depuis le
  // premier vers, tout en haut. Défilement posé à la main, contre le vers
  // tel qu'il est dessiné, après le nouveau rendu (les lignes changent de
  // hauteur) et corrigé tant qu'il bouge : scrollIntoView de CodeMirror
  // laissait le vers sous la barre collante, ou un vers plus haut.
  const pane = $('.editor-pane')
  const ajuster = (reste) => {
    if (haut === 0) { pane.scrollTop = 0; return }
    const c = view.coordsAtPos(haut, 1)
    if (!c) { view.dispatch({ effects: EditorView.scrollIntoView(haut, { y: 'start' }) }) } else {
      const ecart = c.top - ($('.retour').getBoundingClientRect().bottom + 14)
      if (Math.abs(ecart) < 2) return
      pane.scrollTop += ecart
    }
    if (reste > 0) requestAnimationFrame(() => requestAnimationFrame(() => ajuster(reste - 1)))
  }
  requestAnimationFrame(() => requestAnimationFrame(() => ajuster(3)))
  // en sortant du texte seul, l'analyse qui revient redessine les lignes
  // phonétiques : on recale une fois de plus après elle (si elle vient vite)
  recalerTexteSeul = texteSeul ? null : ajuster
  if (recalerTexteSeul) setTimeout(() => { if (recalerTexteSeul === ajuster) recalerTexteSeul = null }, 3000)
  if (!texteSeul) { renderSidebar(); scheduleAnalysis(0) }
  rendreFocus()
}

// ---- settings page -------------------------------------------------------

function renderCalibrationChoices () {
  const auto = {
    key: 'auto',
    label: 'Selon le régime' + (analysis && analysis.calibration ? ` (ici : ${calLabel(analysis.calibration)})` : ''),
    corpus: 'vers mesuré : classique ; autre : contemporain. Le vers libre moderne se choisit à la main.'
  }
  const opts = [auto, ...toutesCalibrations(), { key: 'none', label: 'Aucune', corpus: 'densités brutes, non comparables d\'un critère à l\'autre' }]
  $('#calibration-choices').innerHTML = opts.map(c => `<label class="choice">
      <input type="radio" name="calibration" value="${esc(c.key)}" ${settings.calibration === c.key ? 'checked' : ''}>
      <span><b>${esc(c.label)}</b>
        <span class="muted small">${esc(c.corpus || '')}${c.n ? ` · ${esc(c.n)} ${esc(c.unit)}` : ''}${c.file ? ` · <code>${esc(c.file)}</code>` : ''}</span>
        ${c.stats ? `<span class="cal-stats">${Object.values(c.stats).map(st => `<span>${esc(st.label)}</span><span>${esc(Number(st.mean).toFixed(4))} ± ${esc(Number(st.sd).toFixed(4))}</span>`).join('')}</span>` : ''}
        ${c.importee ? `<button type="button" class="link small" data-supprimer-cal="${esc(c.key)}">supprimer</button>` : ''}
      </span></label>`).join('')
}

// Import d'une calibration faite avec claudel --calibrer : le serveur la
// vérifie (format, bornes, réglages de claudel) et renvoie sa forme compacte.
function initImportCalibration () {
  const statut = $('#cal-statut')
  const dire = (texte, erreur = false) => { statut.textContent = texte; statut.classList.toggle('error', erreur) }
  $('#importer-cal').addEventListener('click', () => $('#fichier-cal').click())
  $('#fichier-cal').addEventListener('change', async e => {
    const f = e.target.files[0]
    e.target.value = ''
    if (!f) return
    if (f.size > 64 * 1024) { dire('Fichier trop gros pour une calibration (64 Ko au plus).', true); return }
    dire('Vérification…')
    try {
      const chiffres = await post('/api/calibrations/verifier', { contenu: await f.text() })
      const label = (prompt('Nom de cette calibration :', f.name.replace(/\.json$/i, '')) || '').trim().slice(0, 80)
      if (!label) { dire(''); return }
      const key = 'importee:' + Date.now().toString(36)
      importees.push({ key, label, ...chiffresCalibration(chiffres) }); saveImportees()
      settings.calibration = key
      renderCalibrationChoices(); frameChanged()
      dire(`« ${label} » importée (${chiffres.n} poèmes) et choisie.`)
    } catch (err) {
      dire('Calibration refusée : ' + err.message, true)
    }
  })
  $('#calibration-choices').addEventListener('click', e => {
    const key = e.target.dataset.supprimerCal
    if (!key) return
    e.preventDefault()
    const c = importees.find(x => x.key === key)
    if (!c || !confirm(`Supprimer la calibration « ${c.label} » de ce navigateur ?`)) return
    importees = importees.filter(x => x.key !== key); saveImportees()
    if (settings.calibration === key) settings.calibration = 'auto'
    renderCalibrationChoices(); frameChanged()
  })
}

function renderWeightsTexte () {
  $('#weights-defaut').textContent = settings.weights
    ? 'Poids réglés à la main, pour tous les poèmes.'
    : `Poids par défaut, selon le régime du poème (ici : ${analysis ? analysis.mode : '…'}) : ` +
      'en vers classique, rimes 1, échos 0,5 ; en vers contemporain, rimes 0,5, échos 1 ; insistances 0,5 et rythme 1 dans les deux.'
}

function renderWeights () {
  const p = poidsEffectifs()
  renderWeightsTexte()
  $('#weights').innerHTML = Object.keys(CRIT_SHORT).map(k => {
    const label = CRIT_LABELS[k]
    const w = Number(p[k] ?? 1)
    return `<label class="weight"><span>${esc(label || k)}</span>
      <input type="range" min="0" max="3" step="0.1" value="${w}" data-weight="${k}"><output>${w.toFixed(1)}</output></label>`
  }).join('')
}

function renderSettings () {
  document.querySelectorAll('input[name=mode]').forEach(r => { r.checked = r.value === settings.mode })
  document.querySelectorAll('input[name=registre]').forEach(r => { r.checked = r.value === settings.registre })
  renderCalibrationChoices()
  renderWeights()
  document.querySelectorAll('[data-layer]').forEach(cb => { cb.checked = !!settings.layers[cb.dataset.layer] })
  $('#topk').value = settings.topk; $('#topk-out').textContent = settings.topk
  renderPreview()
}

function frameChanged (delay = 0) {
  saveSettings(); renderFrame(); scheduleAnalysis(delay)
}

// #reglages : réglages ; le reste : l'éditeur.
// Réglages en deux onglets : Analyse (ce qui fait le score) et Affichage (ce
// que l'éditeur montre). L'onglet choisi reste jusqu'au rechargement.
let ongletReglages = 'analyse'

function montrerOnglet (nom, focus = false) {
  ongletReglages = nom
  for (const b of document.querySelectorAll('.onglet')) {
    const actif = b.dataset.onglet === nom
    b.setAttribute('aria-selected', String(actif))
    b.tabIndex = actif ? 0 : -1
    $('#' + b.getAttribute('aria-controls')).hidden = !actif
    if (actif && focus) b.focus()
  }
}

function initOnglets () {
  const noms = [...document.querySelectorAll('.onglet')].map(b => b.dataset.onglet)
  for (const b of document.querySelectorAll('.onglet')) {
    b.addEventListener('click', () => montrerOnglet(b.dataset.onglet))
    b.addEventListener('keydown', e => {
      if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return
      e.preventDefault()
      const i = noms.indexOf(ongletReglages) + (e.key === 'ArrowRight' ? 1 : -1)
      montrerOnglet(noms[(i + noms.length) % noms.length], true)
    })
  }
}

function route () {
  const onSettings = location.hash === '#reglages'
  $('#editor-view').hidden = onSettings
  $('#settings-view').hidden = !onSettings
  document.body.classList.toggle('settings', onSettings)
  // le résumé du cadre et « Réglages » ouvrent les réglages, puis y ramènent
  // de là à l'éditeur
  for (const lien of [$('#frame'), $('#settings-link')]) {
    lien.setAttribute('href', onSettings ? '#' : '#reglages')
    lien.setAttribute('aria-pressed', String(onSettings))
  }
  $('#settings-link').title = onSettings ? 'Revenir à l’éditeur' : 'Ouvrir les réglages'
  renderFrame()
  if (onSettings) { renderSettings(); return }
  view.requestMeasure()
  mesurerColonne() // l'éditeur était masqué : une mesure a pu attendre
  redraw(); renderSidebar()
  rendreFocus()
}

// ---- largeur du panneau latéral : poignée à glisser (ou flèches au clavier)

const LARGEUR_DEFAUT = 440
const bornerLargeur = (w) => Math.round(Math.max(280, Math.min(w, window.innerWidth - 320)))

function poserLargeur (w, garder = true) {
  const largeur = bornerLargeur(w)
  $('#editor-view').style.setProperty('--largeur-panneau', largeur + 'px')
  $('#separateur').setAttribute('aria-valuenow', largeur)
  if (garder) { settings.largeurPanneau = largeur; saveSettings() }
}

function initSeparateur () {
  const sep = $('#separateur')
  if (settings.largeurPanneau) poserLargeur(settings.largeurPanneau, false)
  sep.addEventListener('pointerdown', e => {
    if (e.button !== 0) return
    e.preventDefault()
    sep.setPointerCapture(e.pointerId)
    document.body.classList.add('redimension')
    const droite = $('#editor-view').getBoundingClientRect().right
    const bouger = (ev) => poserLargeur(droite - ev.clientX - sep.offsetWidth / 2)
    const lacher = () => {
      sep.removeEventListener('pointermove', bouger)
      document.body.classList.remove('redimension')
    }
    sep.addEventListener('pointermove', bouger)
    sep.addEventListener('pointerup', lacher, { once: true })
    sep.addEventListener('pointercancel', lacher, { once: true })
  })
  sep.addEventListener('dblclick', () => poserLargeur(LARGEUR_DEFAUT))
  sep.addEventListener('keydown', e => {
    const pas = e.shiftKey ? 64 : 16
    const actuelle = $('.sidebar').getBoundingClientRect().width
    if (e.key === 'ArrowLeft') { poserLargeur(actuelle + pas); e.preventDefault() }
    if (e.key === 'ArrowRight') { poserLargeur(actuelle - pas); e.preventDefault() }
  })
  // une fenêtre rétrécie ne doit pas écraser l'éditeur
  window.addEventListener('resize', () => { if (settings.largeurPanneau) poserLargeur(settings.largeurPanneau, false) })
}

// Titre du poème centré sur le texte du poème (la colonne des vers, gouttières
// exclues), pas sur l'en-tête : la grille de .bar-haut le centre sur l'en-tête,
// on le décale ensuite (--decalage-titre), sans jamais le pousser sur
// « Atelier » (le lien : le h1 s'étire sur sa colonne) ni sur Réglages. Poème masqué (réglages, vue Analyse) : centré
// sur l'en-tête. Téléphones : le CSS ignore le décalage.
function centrerTitre () {
  const titre = $('#poeme-titre')
  const texte = $('.cm-content')
  titre.style.removeProperty('--decalage-titre')
  const zone = texte?.getBoundingClientRect()
  if (!zone || !zone.width) return
  const t = titre.getBoundingClientRect()
  const gauche = $('#home').getBoundingClientRect().right + 20
  const droite = $('.bar-liens').getBoundingClientRect().left - 20
  const voulu = (zone.left + zone.right) / 2 - (t.left + t.right) / 2
  const decalage = Math.min(Math.max(voulu, gauche - t.left), droite - t.right)
  if (Math.abs(decalage) >= 1) titre.style.setProperty('--decalage-titre', Math.round(decalage) + 'px')
}

function initCentrageTitre () {
  // taille du titre, de l'en-tête, du volet et de la colonne du poème : couvre
  // fenêtre, séparateur, largeur mesurée du poème, Texte seul, changement de
  // vue ; le décalage (translate) ne change aucune taille, donc pas de boucle
  const obs = new ResizeObserver(() => centrerTitre())
  for (const el of [$('#poeme-titre'), $('.bar-haut'), $('.editor-pane'), $('.cm-content')]) if (el) obs.observe(el)
}

function initControls () {
  initSeparateur()
  initCentrageTitre()
  initNouveauVers()
  initOnglets()
  $('#vues').addEventListener('click', e => {
    const b = e.target.closest('[data-vue]')
    if (b) montrerVue(b.dataset.vue === 'analyse')
  })
  $('#settings-view').addEventListener('change', e => {
    const t = e.target
    if (t.name === 'mode') { settings.mode = t.value; frameChanged() }
    if (t.name === 'registre') { settings.registre = t.value; frameChanged() }
    if (t.name === 'calibration') { settings.calibration = t.value; frameChanged() }
    if (t.dataset.layer) { settings.layers[t.dataset.layer] = t.checked; saveSettings(); redraw() }
  })
  $('#weights').addEventListener('input', e => {
    const key = e.target.dataset.weight
    if (!key) return
    // le premier réglage part des poids appliqués à ce moment-là
    if (!settings.weights) settings.weights = { ...poidsEffectifs() }
    settings.weights[key] = Number(e.target.value)
    e.target.nextElementSibling.textContent = Number(e.target.value).toFixed(1)
    frameChanged(150)
    renderWeightsTexte() // pas renderWeights : redessiner les curseurs couperait le glissement
  })
  $('#weights-reset').addEventListener('click', () => {
    settings.weights = null
    frameChanged(); renderWeights()
  })
  $('#topk').addEventListener('input', e => {
    settings.topk = Number(e.target.value); $('#topk-out').textContent = settings.topk; saveSettings(); redraw()
  })
  initImportCalibration()
  window.addEventListener('hashchange', route)
  document.addEventListener('keydown', e => {
    if (e.key === 'Escape' && location.hash === '#reglages') location.hash = ''
  })
  fetch('/api/calibrations', { headers: { Accept: 'application/json' } }).then(r => r.json()).then(j => {
    if (j.calibrations) calibrations = j.calibrations
    // calibration gardée dans ce navigateur mais disparue (Châtiments, Racine…)
    if (!calibrationConnue(settings.calibration)) {
      settings.calibration = 'auto'; frameChanged()
    }
    renderFrame(); if (!$('#settings-view').hidden) renderCalibrationChoices()
  }).catch(() => {})

  // ---- editor page ----
  $('#baseline-set').addEventListener('click', e => {
    if (!analysis || e.currentTarget.getAttribute('aria-disabled') === 'true') return
    baseline = {
      score: analysis.score,
      calibrated: analysis.calibrated,
      calibration: settings.calibration,
      frame: frameKey(),
      criteria: Object.fromEntries(analysis.criteria.map(c => [c.key, critValue(c)])),
      percentiles: Object.fromEntries(analysis.criteria.map(c => [c.key, c.percentile]))
    }
    store.set('baseline', baseline); renderScore(); renderLine()
  })
  $('#baseline-clear').addEventListener('click', () => { baseline = null; store.set('baseline', null); renderScore(); renderLine() })

  $('#keep-variant').addEventListener('click', () => { keepVariant(); rendreFocus() })
  const tryInput = $('#try-input')
  tryInput.addEventListener('focus', () => {
    // start from the line as it stands: most versions are small edits
    if (!tryInput.value) {
      tryInput.value = view.state.doc.line(cursorLine() + 1).text.trim()
      tryInput.setSelectionRange(tryInput.value.length, tryInput.value.length)
    }
  })
  tryInput.addEventListener('keydown', e => {
    if (e.key === 'Escape') { tryInput.value = ''; view.focus() }
  })
  $('#try-form').addEventListener('submit', e => {
    e.preventDefault()
    const lineNo = cursorLine()
    const text = tryInput.value.normalize('NFC')
    if (!text.trim() || text.trim() === view.state.doc.line(lineNo + 1).text.trim()) return
    addVariant(lineNo, text)
    tryInput.select()
  })
  $('#variants').addEventListener('click', e => {
    const drop = e.target.closest('[data-drop]')
    if (drop) {
      const lineNo = cursorLine()
      const list = (variants.get(lineNo) || []).filter(t => t !== drop.dataset.drop)
      if (list.length) variants.set(lineNo, list); else variants.delete(lineNo)
      saveVariants(); renderLine(); scheduleAnalysis(0)
      return
    }
    const use = e.target.closest('[data-use]')
    if (use) useVariant(use.dataset.use)
  })

  document.querySelectorAll('.tab').forEach(t => t.addEventListener('click', () => {
    settings.tab = t.dataset.tab; saveSettings(); renderReps(); updateHot()
  }))

  // hover anywhere (text, phonetic line, sidebar list) highlights one repetition
  document.addEventListener('mouseover', e => {
    const el = e.target.closest('[data-rep]')
    const id = el ? el.dataset.rep : null
    if (id !== hotRep) { hotRep = id; updateHot() }
  })
  $('#reps').addEventListener('click', e => {
    const item = e.target.closest('.rep')
    if (!item) return
    pinnedRep = pinnedRep === item.dataset.rep ? null : item.dataset.rep
    updateHot()
  })

  $('#exporter').addEventListener('change', e => {
    const quoi = e.target.value
    e.target.value = ''
    const nom = nomDeFichier(poeme.titre)
    if (quoi === 'poeme') telecharger(view.state.doc.toString(), nom + '.txt', 'text/plain')
    if (quoi === 'travail') telecharger(exporterTravail(etatDuTravail()), nom + '.atelier.json', 'application/json')
    if (quoi === 'poeme' || quoi === 'travail') definirEtat({ ...etatPoeme, modifie: false })
    if (quoi === 'rapport') {
      if (!analysis) { setStatus('Rien à exporter : le poème est vide ou pas encore analysé.', true); return }
      telecharger(rapportTexte(analysis, {
        titre: poeme.titre,
        lignes: view.state.doc.toString().split('\n'),
        lectures: transcriptions,
        cadre: $('#frame').textContent,
        calibration: calLabel(settings.calibration === 'auto' ? analysis.calibration : settings.calibration) +
          (settings.calibration === 'auto' ? ' (auto)' : '')
      }), nom + '.rapport.txt', 'text/plain')
    }
    rendreFocus()
  })

  // ---- exemples (config/exemples.yml) ----
  fetch('/api/exemples', { headers: { Accept: 'application/json' } }).then(r => r.json()).then(j => {
    exemples = Array.isArray(j.exemples) ? j.exemples : []
    const sel = $('#exemples')
    for (const ex of exemples) sel.append(new Option(ex.auteur ? `${ex.titre} — ${ex.auteur}` : ex.titre, String(ex.id)))
    sel.hidden = !exemples.length
    reconnaitreExemples()
  }).catch(() => { $('#exemples').hidden = true })
  $('#exemples').addEventListener('change', e => {
    const ex = exemples.find(x => String(x.id) === e.target.value)
    e.target.value = ''
    if (!ex) return
    ouvrirExemple(ex)
  })
  async function ouvrirExemple (ex) {
    if (!await avantDeQuitter('exemple')) return
    if (etatPoeme.exemple == null) mettreDeCote()
    chargerTexte(ex.texte, {}, { titre: ex.auteur ? `${ex.titre} — ${ex.auteur}` : ex.titre })
    definirEtat({ exemple: ex.id, modifie: false })
    afficherRevenir()
    // chaque exemple se lit dans son régime et se compare au corpus qui lui
    // correspond (config/exemples.yml)
    settings.mode = ex.mode || 'auto' // sans régime précisé : détection, comme les calibrations
    if (ex.calibration && calibrations.some(c => c.key === ex.calibration)) settings.calibration = ex.calibration
    frameChanged()
    if (!$('#settings-view').hidden) renderSettings()
    rendreFocus()
  }

  // ---- poème en cours (gardé dans ce navigateur seulement) ----
  $('#nouveau').addEventListener('click', async () => {
    if (!await avantDeQuitter('remplacer')) return
    oublierMisDeCote()
    chargerTexte('', {}, { titre: '' })
    definirEtat({ exemple: null, modifie: false })
    // un poème qu'on écrit repart du régime détecté et de la calibration de
    // ce régime, quel que soit le cadre laissé par un exemple ; le registre
    // reste celui choisi
    settings.mode = 'auto'
    settings.calibration = 'auto'
    frameChanged()
    rendreFocus()
  })
  $('#ouvrir').addEventListener('click', () => $('#fichier').click())
  $('#fichier').addEventListener('change', async e => {
    const f = e.target.files[0]
    e.target.value = ''
    if (!f) return
    if (f.size > 256 * 1024) { setStatus('Fichier trop gros pour un poème (256 Ko au plus).', true); return }
    await ouvrirContenu(f.name, decoder(await f.arrayBuffer()))
  })
  // Un poème (.txt, titre : le nom du fichier ; .md, sans ses marques, titre :
  // le sien s'il en a un) ou un travail exporté (.json), par « Ouvrir… ».
  // Faux si rien n'a été ouvert.
  async function ouvrirContenu (nom, contenu) {
    if (/\.json$/i.test(nom) || contenu.trimStart().startsWith('{')) {
      let travail
      try { travail = lireTravail(contenu) } catch (err) { setStatus('Fichier refusé : ' + err.message, true); return false }
      if (!await avantDeQuitter('remplacer')) return false
      oublierMisDeCote()
      chargerTravail(travail)
      definirEtat({ exemple: null, modifie: false })
      return true
    }
    if (!await avantDeQuitter('remplacer')) return false
    oublierMisDeCote()
    const md = /\.(md|markdown)$/i.test(nom) ? lireMarkdown(contenu) : null
    const texte = md ? md.texte : contenu.replace(/\r\n?/g, '\n').normalize('NFC')
    chargerTexte(texte, {}, { titre: (md && md.titre) || nom.replace(/\.[^.]*$/, '') })
    definirEtat({ exemple: null, modifie: false })
    return true
  }

  $('#revenir').addEventListener('click', revenir)
  afficherRevenir()
  $('#poeme-titre').addEventListener('click', () => {
    const titre = prompt('Titre du poème :', poeme.titre || '')
    if (titre == null) return
    poeme = { titre: titre.trim().slice(0, 200) }
    store.set('poeme', poeme)
    marquerModifie()
    renderPoemeTitre()
  })

  $('#texte-seul').addEventListener('click', basculerTexteSeul)
  $('#vers-precedent').addEventListener('click', () => allerAuVers(-1))
  $('#vers-suivant').addEventListener('click', () => allerAuVers(1))

  // ---- lecture corrigée ----
  // « ? » en haut de l'éditeur : l'aide est dans le title (survol) ; un clic
  // l'ouvre aussi en bulle (écran tactile, clavier) ; un clic ailleurs ou
  // Échap la referme
  const aide = (ouverte) => {
    $('#aide-lecture-texte').hidden = !ouverte
    $('#aide-lecture').setAttribute('aria-expanded', String(ouverte))
  }
  $('#aide-lecture').addEventListener('click', () => aide($('#aide-lecture-texte').hidden))
  document.addEventListener('click', e => {
    if (!e.target.closest('#aide-lecture, #aide-lecture-texte')) aide(false)
  })
  document.addEventListener('keydown', e => { if (e.key === 'Escape' && !$('#aide-lecture-texte').hidden) aide(false) })
  // ✎ au bout de la ligne phonétique : corriger la lecture sur place
  document.addEventListener('click', e => {
    const el = e.target.closest('.ipa [data-lecture]')
    if (!el) return
    e.preventDefault()
    ouvrirLecture(Number(el.dataset.lecture))
  })
  // double-clic sur la ligne phonétique : la corriger, comme ✎. Les syllabes
  // et séparateurs, qu'un clic simple bascule, en sont exclus (sauf sans le
  // calque rythme, où un clic n'y fait rien). Ailleurs sur la ligne, un clic
  // simple met le curseur au bout du vers, comme avant que la ligne ne
  // reçoive les clics.
  const surLaLigne = e => {
    const ligne = e.target.closest('.ipa[data-vers]')
    if (!ligne || e.target.closest('button')) return null
    if (settings.layers.rythme && e.target.closest('[data-vi]')) return null
    return ligne
  }
  document.addEventListener('mousedown', e => { if (surLaLigne(e)) e.preventDefault() }) // ni sélection, ni perte du focus
  // clic droit n'importe où sur la ligne phonétique (syllabes comprises) :
  // la corriger, sans avoir à mettre le curseur sur le vers comme pour Alt+L.
  // Pas sur un écran tactile, où l'appui long est pour les accents.
  document.addEventListener('contextmenu', e => {
    if (ecranTactile.matches) return
    const ligne = e.target.closest('.ipa[data-vers]')
    if (!ligne || e.target.closest('input, textarea')) return
    if (ouvrirLecture(Number(ligne.dataset.vers))) e.preventDefault()
  })
  document.addEventListener('dblclick', e => {
    const ligne = surLaLigne(e)
    if (!ligne) return
    e.preventDefault()
    ouvrirLecture(Number(ligne.dataset.vers))
  })
  document.addEventListener('click', e => {
    const ligne = surLaLigne(e)
    if (!ligne || e.detail > 1) return
    const v = analysis && analysis.verses[Number(ligne.dataset.vers)]
    if (!v || v.line >= view.state.doc.lines) return
    view.dispatch({ selection: { anchor: view.state.doc.line(v.line + 1).to } })
    view.focus()
  })
  // clic sur la ligne phonétique : une syllabe bascule son accent, un
  // séparateur la fin de groupe (la lecture du vers devient corrigée). Sur un
  // écran tactile, les séparateurs sont trop étroits pour un doigt : toucher
  // une syllabe y finit ou rouvre le groupe (finDeGroupeTouchee), l'accent
  // bascule par un appui long (appuiLong, plus bas).
  document.addEventListener('click', e => {
    const el = e.target.closest('.ipa [data-vi]')
    if (!el || !settings.layers.rythme) return
    e.preventDefault()
    if (Date.now() < clicApresAppui) return // le relâché d'un appui long
    const vi = Number(el.dataset.vi)
    if (el.dataset.coupe != null) basculerSurLaLigne(vi, { coupe: Number(el.dataset.coupe) })
    else if (!ecranTactile.matches) basculerAccent(vi, Number(el.dataset.si))
    else {
      const c = finDeGroupeTouchee(analysis && analysis.verses[vi], Number(el.dataset.si))
      if (c != null) basculerSurLaLigne(vi, { coupe: c })
    }
  })
  appuiLong()
}

// Écran tactile : la coupure que bascule la syllabe +si+ touchée, celle après
// elle, ou après l'e muet qui la suit dans son mot (un groupe finit après son
// e final, son accent sur la syllabe d'avant). Rien pour un e muet, qui ne
// porte pas l'accent, ni pour une syllabe au milieu d'un mot, ni au bout du
// vers (son dernier groupe y finit toujours).
const eMuet = s => s.phones.includes('ə')
function finDeGroupeTouchee (v, si) {
  const s = v && v.syllables[si]
  if (!s || eMuet(s)) return null
  const n = v.syllables.length
  const memeMot = t => s.word != null && t.word === s.word
  let c = si
  while (c + 1 < n && memeMot(v.syllables[c + 1]) && eMuet(v.syllables[c + 1])) c++
  if (c + 1 >= n || memeMot(v.syllables[c + 1])) return null
  return c
}

// Accent d'une syllabe, par un clic ou un appui long.
function basculerAccent (vi, si) {
  const v = analysis && analysis.verses[vi]
  // essai des accents de diction : l'accent de groupe suit sa fin de
  // groupe, sauf celui du dernier groupe, qui peut devenir un ˌ (groupe
  // enjambant de mots fonctionnels : « |-ˌle » ; ailleurs scansion le remet)
  const dernierGroupe = v && !v.syllables.slice(si, -1).some(s => s.group_end)
  if (analysis && analysis.diction && v && v.syllables[si] && v.syllables[si].stress === 'phrase' &&
      !dernierGroupe) return
  basculerSurLaLigne(vi, { accent: si })
}

// Écran tactile : un appui long sur la rangée de syllabes bascule l'accent de
// la syllabe la plus proche du doigt, marquée (.appui) dès que le doigt se
// pose. Un doigt qui bouge (défilement) ou se lève avant DUREE_APPUI_LONG
// annule. Le clic qui suit le relâché est ignoré (clicApresAppui), pour ne
// pas basculer aussi un séparateur sous le doigt.
const DUREE_APPUI_LONG = 450 // ms
let clicApresAppui = 0
function appuiLong () {
  let appui = null // { el, x, y, minuteur }
  const finir = () => {
    if (!appui) return
    clearTimeout(appui.minuteur)
    appui.el.classList.remove('appui')
    appui = null
  }
  document.addEventListener('pointerdown', e => {
    finir()
    if (e.pointerType !== 'touch' || !settings.layers.rythme) return
    const rangee = e.target.closest('.ipa .syls')
    if (!rangee) return
    const syls = [...rangee.querySelectorAll('.syl[data-si]')]
    if (!syls.length) return
    const centre = s => { const r = s.getBoundingClientRect(); return r.left + r.width / 2 }
    const el = syls.reduce((a, b) => Math.abs(centre(b) - e.clientX) < Math.abs(centre(a) - e.clientX) ? b : a)
    el.classList.add('appui')
    appui = {
      el,
      x: e.clientX,
      y: e.clientY,
      minuteur: setTimeout(() => {
        const vi = Number(el.dataset.vi)
        const si = Number(el.dataset.si)
        finir()
        clicApresAppui = Date.now() + 800
        if (navigator.vibrate) navigator.vibrate(15)
        basculerAccent(vi, si)
      }, DUREE_APPUI_LONG)
    }
  })
  document.addEventListener('pointermove', e => {
    if (appui && Math.hypot(e.clientX - appui.x, e.clientY - appui.y) > 10) finir()
  })
  document.addEventListener('pointerup', finir)
  document.addEventListener('pointercancel', finir) // le navigateur défile
  // ni menu « copier », ni sélection du texte phonétique sous un appui long
  document.addEventListener('contextmenu', e => {
    if (ecranTactile.matches && e.target.closest('.ipa .syls')) e.preventDefault()
  })
}

// ---------------------------------------------------------------------------
// poème en cours
// ---------------------------------------------------------------------------

// Le poème ne quitte pas le navigateur : il est gardé dans le localStorage à
// chaque frappe ; Exporter en fait un fichier (poème, travail complet,
// rapport), que Ouvrir sait reprendre.

let exemples = [] // GET /api/exemples

// Texte d'un fichier : UTF-8, ou à défaut Windows-1252 (un vieux .txt
// français ; lu en UTF-8, ses accents deviendraient des « \uFFFD » que le
// serveur refuse sans dire pourquoi).
function decoder (octets) {
  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(octets)
  } catch {
    return new TextDecoder('windows-1252').decode(octets)
  }
}

function telecharger (contenu, nom, type) {
  // Application Android : une WebView ignore le téléchargement d'un blob ;
  // l'application reçoit le texte et propose de le partager ou l'enregistrer.
  if (pont.envoyer('exporter', 'partager', { nom, type, contenu })) return
  const blob = new Blob([contenu], { type: type + ';charset=utf-8' })
  const a = document.createElement('a')
  a.href = URL.createObjectURL(blob); a.download = nom; a.click()
  setTimeout(() => URL.revokeObjectURL(a.href), 1000)
}

// Tout ce qu'il faut pour reprendre la session ailleurs ou plus tard.
function etatDuTravail () {
  const texte = view.state.doc.toString()
  const vers = new Set(texte.split('\n').map(l => l.trim()))
  return {
    titre: poeme.titre,
    texte,
    lectures: Object.fromEntries(Object.entries(transcriptions).filter(([t]) => vers.has(t))),
    versions: variants,
    reglages: { mode: settings.mode, registre: settings.registre, calibration: settings.calibration, poids: settings.weights },
    calibrationImportee: importeeChoisie() || null
  }
}

// Reprend un travail lu par lireTravail : texte, lectures, versions,
// réglages et, s'il y a lieu, la calibration importée (ajoutée si ce
// navigateur ne l'a pas déjà).
function chargerTravail (t) {
  chargerTexte(t.texte, t.lectures, { titre: t.titre })
  variants = t.versions; saveVariants()
  const r = t.reglages
  if (r.mode) settings.mode = r.mode
  if (r.registre) settings.registre = r.registre
  settings.weights = r.poids && Object.keys(r.poids).length ? { ...poidsEffectifs(), ...r.poids } : null
  if (t.calibrationImportee) {
    const normes = c => JSON.stringify([c.n, c.stats, c.classes])
    const meme = importees.find(c => normes(c) === normes(t.calibrationImportee))
    if (meme) settings.calibration = meme.key
    else {
      const key = 'importee:' + Date.now().toString(36)
      importees.push({ key, ...t.calibrationImportee }); saveImportees()
      settings.calibration = key
    }
  } else if (r.calibration && calibrationConnue(r.calibration)) {
    settings.calibration = r.calibration
  }
  frameChanged()
  renderLine()
  view.dispatch({ effects: refreshDecos.of(null) })
  setStatus(`« ${t.titre || 'Sans titre'} » repris.`)
}


function renderPoemeTitre () {
  const el = $('#poeme-titre')
  // « Titre — Auteur » (les exemples) : l'auteur à part, que le CSS passe à
  // la ligne sur téléphone ; on coupe au dernier tiret, le titre peut en avoir
  const texte = poeme.titre || 'Sans titre'
  const coupe = texte.lastIndexOf(' — ')
  el.replaceChildren()
  const span = (classe, contenu) => {
    const s = document.createElement('span')
    s.className = classe
    s.textContent = contenu
    el.append(s)
  }
  if (coupe > 0 && coupe + 3 < texte.length) {
    span('titre-oeuvre', texte.slice(0, coupe))
    span('titre-tiret', ' — ')
    span('titre-auteur', texte.slice(coupe + 3))
  } else {
    span('titre-oeuvre', texte)
  }
  el.classList.toggle('vide', !poeme.titre)
  el.title = 'Renommer le poème (gardé dans ce navigateur seulement)'
}

const nomDeFichier = (titre) => (titre || 'poeme').normalize('NFKD').replace(/\p{Mn}/gu, '')
  .toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 60) || 'poeme'

// Un seul poème à soi, plus les exemples du menu. Ouvrir un exemple met son
// poème de côté (« ↩ revenir à … » le rétablit) ; Nouveau et Ouvrir le
// remplacent, après avertissement s'il a des modifications non exportées.
// Quitter un exemple modifié avertit aussi (ses modifications se perdent).
// Fermer l'onglet ne perd rien : tout reste dans le localStorage.

function instantane () {
  return {
    titre: poeme.titre,
    texte: view.state.doc.toString(),
    lectures: transcriptions,
    versions: Object.fromEntries(variants),
    cadre: { mode: settings.mode, registre: settings.registre, calibration: settings.calibration }
  }
}

const misDeCote = () => {
  const p = store.get('precedent', null)
  return p && typeof p.texte === 'string' && p.texte.trim() ? p : null
}

// Son propre poème, mis de côté pendant qu'on lit des exemples
function mettreDeCote () {
  const avant = instantane()
  store.set('precedent', avant.texte.trim() ? { ...avant, modifie: etatPoeme.modifie, colonne: largeurPoeme } : null)
}

function oublierMisDeCote () {
  store.set('precedent', null)
  afficherRevenir()
}

// Navigateur d'avant ce suivi : le poème à l'écran ou mis de côté peut être un
// exemple intact, reconnu à son texte (sans lectures ni versions) ; un exemple
// mis de côté se retrouve dans le menu, il est oublié.
function reconnaitreExemples () {
  const intact = (texte, lectures, versions) => exemples.find(ex => ex.texte.trim() === texte.trim()) &&
    !Object.keys(lectures || {}).length && !Object.values(versions || {}).some(l => l.length)
  if (etatDeduit && etatPoeme.exemple == null) {
    const t = view.state.doc.toString()
    if (t.trim() && intact(t, transcriptions, Object.fromEntries(variants))) {
      definirEtat({ exemple: exemples.find(ex => ex.texte.trim() === t.trim()).id, modifie: false })
    }
  }
  const p = misDeCote()
  if (p && intact(p.texte, p.lectures, p.versions)) store.set('precedent', null)
  afficherRevenir()
}

function afficherRevenir () {
  const p = misDeCote()
  const bouton = $('#revenir')
  bouton.hidden = !p
  if (p) bouton.textContent = `↩ revenir à « ${p.titre || 'Sans titre'} »`
}

// Ce que l'action ferait perdre, et la question à poser s'il y a lieu.
// action : 'exemple' (ouvrir un exemple), 'revenir' (à son poème),
// 'remplacer' (Nouveau, Ouvrir). Vrai : on peut continuer.
async function avantDeQuitter (action) {
  const risques = []
  const aExporter = []
  const titre = t => `« ${t || 'Sans titre'} »`
  const texte = view.state.doc.toString()
  if (etatPoeme.exemple != null) {
    if (etatPoeme.modifie && texte.trim()) risques.push(`Vos modifications de l'exemple ${titre(poeme.titre)} seront perdues.`)
  } else if (action === 'remplacer' && etatPoeme.modifie && texte.trim()) {
    risques.push(`Votre poème ${titre(poeme.titre)} a des modifications non exportées.`)
    aExporter.push(() => telecharger(exporterTravail(etatDuTravail()), nomDeFichier(poeme.titre) + '.atelier.json', 'application/json'))
  }
  // le poème mis de côté se perd quand on le remplace, ou quand le poème à
  // l'écran (à soi) prend sa place pour aller lire un exemple
  const p = misDeCote()
  const perdu = action === 'remplacer' || (action === 'exemple' && etatPoeme.exemple == null)
  if (p && perdu && p.modifie !== false) {
    risques.push(`Votre poème ${titre(p.titre)}, gardé de côté, a des modifications non exportées.`)
    aExporter.push(() => telecharger(exporterTravail({
      titre: p.titre, texte: p.texte, lectures: p.lectures || {},
      versions: new Map(Object.entries(p.versions || {})),
      reglages: { ...(p.cadre || {}), poids: null },
      calibrationImportee: null
    }), nomDeFichier(p.titre) + '.atelier.json', 'application/json'))
  }
  if (!risques.length) return true
  const reponse = await demander(risques, { exporter: aExporter.length > 0 })
  if (reponse === 'exporter') aExporter.forEach(f => f())
  return reponse === 'exporter' || reponse === 'continuer'
}

// Application Android : le bouton retour ferme d'abord ce qui est ouvert dans
// la page, une chose à la fois, et ne quitte l'application que s'il n'y a
// rien (AtelierWebFragment l'appelle ; vrai si la page s'en est chargée).
// « Texte seul » est un mode d'affichage, pas une vue ouverte : il reste.
function retourNatif () {
  const boite = $('#avertissement')
  if (boite.open) { boite.close(); return true } // returnValue vide : 'annuler'
  if (edition) { fermerLecture(false, { rendreLeFocus: false }); return true }
  const bulle = $('#aide-lecture-texte')
  if (!bulle.hidden) {
    bulle.hidden = true
    $('#aide-lecture').setAttribute('aria-expanded', 'false')
    return true
  }
  if (location.hash === '#reglages') { location.hash = ''; return true }
  if (document.body.classList.contains('vue-analyse')) { montrerVue(false); return true }
  return false
}
window.retourNatif = retourNatif

// Boîte d'avertissement (#avertissement) : 'exporter', 'continuer' ou
// 'annuler' (Échap, ou fermeture).
function demander (lignes, { exporter }) {
  const boite = $('#avertissement')
  $('#avert-texte').replaceChildren(...lignes.map(l => Object.assign(document.createElement('p'), { textContent: l })))
  $('#avert-exporter').hidden = !exporter
  $('#avert-continuer').textContent = exporter ? 'Continuer sans exporter' : 'Continuer'
  $('#avert-aide').hidden = !exporter
  boite.returnValue = ''
  return new Promise(resolve => {
    boite.addEventListener('close', () => { resolve(boite.returnValue || 'annuler'); rendreFocus() }, { once: true })
    boite.showModal()
    ;(exporter ? $('#avert-exporter') : $('#avert-annuler')).focus()
  })
}

async function revenir () {
  const p = misDeCote()
  if (!p) return
  const depuisExemple = etatPoeme.exemple != null
  if (depuisExemple && !await avantDeQuitter('revenir')) return
  // navigateur d'avant : deux poèmes à soi, échangés comme avant
  const courant = depuisExemple ? null : { ...instantane(), modifie: etatPoeme.modifie, colonne: largeurPoeme }
  chargerTexte(p.texte, p.lectures || {}, { titre: p.titre || '' }, { colonne: p.colonne ?? null })
  variants = new Map(Object.entries(p.versions || {}).map(([k, v]) => [Number(k), v])); saveVariants()
  if (p.cadre) {
    if (p.cadre.mode) settings.mode = p.cadre.mode
    if (p.cadre.registre) settings.registre = p.cadre.registre
    if (p.cadre.calibration && calibrationConnue(p.cadre.calibration)) settings.calibration = p.cadre.calibration
  }
  definirEtat({ exemple: null, modifie: p.modifie !== false })
  frameChanged()
  renderLine()
  view.dispatch({ effects: refreshDecos.of(null) })
  store.set('precedent', courant && courant.texte.trim() ? courant : null)
  afficherRevenir()
  rendreFocus()
}

// colonne : undefined, la colonne se mesure (poème chargé) ; une largeur ou
// null (820px), celle gardée avec le poème mis de côté
function chargerTexte (texte, lues, p, { colonne } = {}) {
  ligneOuverte = false
  chargement = true
  variants = new Map(); saveVariants(); variantScores = null
  view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: texte } })
  chargement = false
  transcriptions = { ...lues }
  store.set('transcriptions', transcriptions)
  poeme = p
  store.set('poeme', poeme)
  baseline = null; store.set('baseline', null)
  // rien de l'ancien poème ne reste à l'écran en attendant la nouvelle
  // analyse : vers courant, essai de version, lecture, marques du texte
  analysis = null; index = null; pinnedRep = null; hotRep = null; updateHot()
  lastCursorLine = -1
  $('#try-input').value = ''
  edition = null
  view.dispatch({ effects: refreshDecos.of(null) })
  renderSidebar()
  renderPoemeTitre()
  if (colonne !== undefined || !texte.trim()) { mesureColonne = null; poserColonne(colonne ?? null) } else { mesureColonne = 'texte'; mesurerColonne() }
  scheduleAnalysis(0)
}

initControls()
appliquerTexteSeul()
renderPoemeTitre()
renderFrame()
route()
scheduleAnalysis(0)
poserColonne(largeurPoeme) // celle du poème au dernier chargement
// une mesure qui attendait (chargé sur un petit écran) se fait quand la
// fenêtre s'élargit
window.addEventListener('resize', () => mesurerColonne())
