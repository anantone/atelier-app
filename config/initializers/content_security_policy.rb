# Politique de sécurité du contenu : rien de tiers, aucun script en ligne.
#
# - script-src 'self' : seuls s'exécutent les bundles de l'atelier, application.js
#   (Turbo) et editeur.js (pas de nonce de script : il n'y a aucun script en ligne).
# - style-src-elem : la feuille de l'application, plus les <style> portant le
#   nonce de la requête (feuilles injectées par CodeMirror via
#   EditorView.cspNonce, et #hot-style).
# - style-src-attr 'unsafe-inline' : les décorations de l'éditeur colorent les
#   lettres par l'attribut style ; un attribut style ne peut pas exécuter de
#   script.
Rails.application.configure do
  config.content_security_policy do |policy|
    policy.default_src :self
    policy.script_src :self
    policy.style_src :self
    policy.style_src_elem :self
    policy.style_src_attr :unsafe_inline
    policy.img_src :self, :data
    policy.font_src :self
    policy.connect_src :self
    policy.object_src :none
    policy.base_uri :self
    policy.form_action :self
    policy.frame_ancestors :none
  end

  config.content_security_policy_nonce_generator = ->(_request) { SecureRandom.base64(16) }
  config.content_security_policy_nonce_directives = %w[style-src-elem]
end
