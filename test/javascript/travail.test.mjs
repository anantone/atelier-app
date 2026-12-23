// yarn test
import test from 'node:test'
import assert from 'node:assert/strict'
import { exporterTravail, lireTravail, chiffresCalibration } from '../../app/javascript/travail.js'

const CRITERES = ['rimes', 'echos', 'insistances', 'motifs_rythmiques']
const cents = Array.from({ length: 101 }, (_, i) => i / 1000)
const normes = (n) => ({ n, stats: Object.fromEntries(CRITERES.map(k => [k, { moyenne: 0.1, ecart_type: 0.02, centiles: cents }])) })
const aller = (calibrationImportee) => lireTravail(exporterTravail({
  titre: 'Essai', texte: 'un vers', lectures: {}, versions: new Map(), reglages: {}, calibrationImportee
})).calibrationImportee

test('une calibration importée revient entière d\'un travail exporté', () => {
  const libre = { label: 'la mienne', ...normes(40), centiles_score: cents }
  libre.stats.motifs_rythmiques.ajustement_longueur = { pente: 0.04, log_moyen: 2.2 }
  assert.deepEqual(aller(libre), libre)
  // même ordre des clés : chargerTravail (editeur.js) compare les JSON
  assert.equal(JSON.stringify(aller(libre).stats), JSON.stringify(libre.stats))

  const classique = { label: 'classique', ...normes(90), classes: { courts: normes(40), longs: normes(50) } }
  assert.deepEqual(aller(classique), classique)
})

test('une calibration sans centiles, ajustement ni classes reste acceptée', () => {
  const ancienne = { label: 'ancienne', ...normes(40) }
  for (const k of CRITERES) delete ancienne.stats[k].centiles
  assert.deepEqual(aller(ancienne), ancienne)
})

test('un ajustement ou des classes mal formés sont refusés', () => {
  const faux = { label: 'x', ...normes(40) }
  faux.stats.motifs_rythmiques.ajustement_longueur = { pente: 'a', log_moyen: 1 }
  assert.throws(() => aller(faux), /ajustement/)
  assert.throws(() => aller({ label: 'x', ...normes(40), classes: { courts: normes(40) } }), /classes/)
})

test('les chiffres envoyés avec une analyse ne portent pas le nom', () => {
  assert.deepEqual(Object.keys(chiffresCalibration({ key: 'importee:1', label: 'secret', ...normes(3) })),
    ['stats', 'n', 'centiles_score', 'classes'])
})
