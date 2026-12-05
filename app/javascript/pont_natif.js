// Pont vers l'application Android (Hotwire Native). Même protocole que
// @hotwired/hotwire-native-bridge, sans Stimulus, que l'atelier n'emploie pas :
// le script que l'application injecte cherche window.HotwireNative.web (ou
// attend « web-bridge:ready »), puis s'y déclare comme adaptateur avec
// setAdapter ; adapterDidUpdateSupportedComponents et receive (réponses de
// l'application) sont les autres méthodes qu'il appelle.
// Côté Android : ExportComponent, composant « exporter ».

class Pont {
  #adaptateur = null
  #dernierId = 0

  setAdapter (adaptateur) { this.#adaptateur = adaptateur }
  adapterDidUpdateSupportedComponents () {}
  receive () {} // l'atelier n'attend pas de réponse

  // L'application a-t-elle ce composant ? (faux dans un navigateur)
  prend (composant) {
    return !!this.#adaptateur?.supportsComponent(composant)
  }

  // Vrai si le message est parti.
  envoyer (composant, evenement, donnees) {
    if (!this.prend(composant)) return false
    this.#adaptateur.receive({
      id: String(++this.#dernierId),
      component: composant,
      event: evenement,
      // l'application ignore un message dont l'adresse n'est pas la sienne
      data: { ...donnees, metadata: { url: window.location.href } }
    })
    return true
  }
}

export const pont = new Pont()

if (!window.HotwireNative) {
  window.HotwireNative = { web: pont }
  document.dispatchEvent(new Event('web-bridge:ready'))
}
