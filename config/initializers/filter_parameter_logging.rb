# Paramètres masqués dans les journaux. Outre les secrets habituels, les
# poèmes eux-mêmes : un texte en cours d'écriture est une donnée personnelle
# et n'a rien à faire dans un journal.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :lines, :candidates, :transcriptions, :texte, :titre, :contenu, :calibration_importee
]
