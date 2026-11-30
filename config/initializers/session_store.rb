# Pas de comptes, rien à se rappeler d'une demande à l'autre : pas de session,
# donc aucun cookie. La protection contre les demandes venues d'autres sites
# repose sur leur origine (ApplicationController#verifier_origine).
Rails.application.config.session_store :disabled
