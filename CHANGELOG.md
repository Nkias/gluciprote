# Journal des changements

Format inspiré de [Keep a Changelog](https://keepachangelog.com/fr/1.1.0/). Le projet suit la numérotation
sémantique à partir de la 1.0.0.

## [1.2.0] : 2026-12-14

**Expérimental, non certifié, sans garantie** : voir l'avertissement médical du [README](README.md). Cette version
ouvre la boucle fermée. Ses fonctions de dosage sont couvertes par des tests automatiques, mais elles n'ont pas
toutes été essayées sur une pompe réelle : à découvrir sous surveillance, une fonction à la fois.

### Ajouté
- **Boucle fermée** : en mode fermé, Gluciprote envoie seul les corrections dès 190 mg/dL quand la prévision à
  30 minutes reste au-dessus de 180, doses bornées (correction entière de 5 U au plus après un repas, 40 % et 2 U au
  plus hors repas). Le repas automatique est dosé en plusieurs fois sans validation, et une montée sans repas annoncé
  est dosée par un repas automatique prudent. Les verrous ne se contournent pas, chaque dose est réservée puis
  revérifiée au dernier moment, et un refus est expliqué par une notification.
- **« Je mange »** : annonce d'un repas en un geste depuis l'écran principal, l'écran verrouillé, l'île dynamique
  et le centre de contrôle (iOS 18), avec une dose de départ calée sur les habitudes de l'heure. Hors boucle fermée,
  une montée sans repas fait poser la question « apéro ou goûter ? ».
- **Repas saisi envoyé seul** : après « Enregistrer » avec une dose, un compte à rebours de 20 secondes annulable
  précède l'envoi. La saisie détaillée reprend et recalcule le repas automatique en cours au lieu de l'arrêter.
- **Bolus en deux fois et bolus sur une durée** (de 30 minutes à 3 heures), réalisés comme des suites de bolus
  normaux. Le plan est annulé si la prévision passe sous 70 mg/dL, et un bouton « Annuler tous les bolus » arrête
  l'insuline restant à envoyer, sans toucher aux glucides.
- **Confirmation par Face ID** d'une dose de repas en boucle semi-fermée quand l'insuline active dépasse 18 U, la
  glycémie est sous 90 mg/dL ou la prévision sous 70 mg/dL.
- **Repas oublié** : ajout de glucides sans insuline, qui remplacent les estimations de l'application sur la même
  période.
- **Vérification de la pompe** : lecture de l'historique de la pompe, comparaison avec le journal de Loop, contrôle
  du réservoir 15 minutes après chaque bolus, bilan du réservoir et bouton « Lire la pompe maintenant ».
- **Dashboard** : bloc « En ce moment », graphes de 3 heures passées et 3 heures de prévision, bilan (temps dans la
  cible, moyenne, hypos, GMI), objectifs réglables et prévision au prochain repas.
- **Rapport pour l'équipe médicale** : statistiques détaillées, période depuis le dernier rendez-vous et une page de
  courbes par jour.
- **Journaux conservés un an**, écrits par ajouts au lieu d'être réécrits en entier, puis archivés et compressés.
- **Alertes** : modes « Toutes » et « Essentielles ». « Loop n'a pas bouclé depuis 1 h » passe la coupure des
  alertes.
- **Photos de repas** : plusieurs photos d'un même plat analysées une seule fois, photo reconnue ajoutée au repas et
  choix d'une photo dans la photothèque.
- **Détecteur de repas Kalman et CUSUM** en observation, sans effet sur les doses.

### Modifié
- Quand Gluciprote pilote la pompe, seule l'insuline réellement injectée compte : les doses déclarées sont retirées
  des calculs.
- Les basales temporaires validées au PDM sont comptées dans les prévisions.
- Le reste d'un repas en cours d'envoi compte dans l'insuline active, pour que Loop ne le propose pas une deuxième
  fois.
- Les glucides sont toujours transmis à Loop, même quand aucune insuline n'est envoyée.
- Graphique de dose : basale programmée en pointillé, bolus en triangles avec la quantité au toucher.
- Glycémie du Dashboard sur fond plein : vert dans la cible, rouge au-dessus, bleu en dessous.
- Le verrou alcool est retiré.

### Corrigé
- Dose de repas comptée deux fois (injectée et déclarée).
- Glucides comptés deux fois quand un repas oublié suivait « Je mange ».
- Dose d'un repas saisi refusée quand les données de Loop avaient quelques minutes de trop : elle attend désormais
  la prochaine boucle (5 minutes au plus), et le vrai motif s'affiche si elle est finalement refusée.
- Faux écarts dans la vérification de la pompe (date de lecture prise au lieu de la date de dose).
- Compteur d'erreurs du journal faussé par un nom de fonction de MedtrumKit.
- Fichiers d'archive vides écrits inutilement.
- Alerte de panne de pompe à tort quand un repas suit une correction.
- Prochain repas faux sur la montre.
- Étiquettes superposées dans la prévision au prochain repas.
- Compilation avec Xcode 26.6.

### Problèmes connus, corrigés dans la prochaine version
- Un envoi dont le résultat est incertain n'est jamais renvoyé : le reste du plan est annulé.
- Les bolus en deux fois et sur une durée se lancent seulement depuis Réglages › Modes, pas depuis l'écran Bolus ni
  depuis « Je mange ».
- La prévision et l'algorithme de Loop ne voient pas encore la part d'un plan qui n'est pas encore envoyée.
- Un envoi tardif reste possible juste après une annulation, « Annuler tous les bolus » peut entrer en conflit avec
  un repas automatique déjà en route, la borne de rattrapage de 30 minutes peut glisser avec le plafond de la pompe,
  et le reste d'un repas n'est pas sérialisé avec l'envoi d'un plan.
- Mode fantôme : le débrief du soir lit encore l'ancien total d'insuline, et « Je mange » entre dans l'historique du
  moteur fantôme.
- La mémoire utilisée par Loop augmente sur plusieurs jours : la mesure est en place, la correction reste à faire.
- Des boucles lentes surviennent quand la pompe ne répond pas : la cause n'est pas prouvée, un délai d'attente plus
  court est prévu.
- Les tests de Loop (LoopTests) ne compilent pas à cause d'une erreur antérieure, donc DoseMathTests n'est pas
  exécuté.
- Une vingtaine de fichiers dépassent 500 lignes et seront découpés.

## [1.1.1] : 2026-12-04

### Corrigé
- Prévisions de Gluciprote complètes quand Loop pilote la pompe : les doses automatiques de Loop et l'écart de basale
  (hausse, baisse, coupure) sont comptés, comme dans Loop. La basale programmée reste le point d'équilibre.
- En mode PDM (pompe simulée), seuls les bolus faits ou déclarés par l'utilisateur sont comptés : les doses de la
  pompe simulée ne sont jamais arrivées.
- Les trois moteurs de prévision (sur mesure, Loop, oref) prennent en compte une dose négative (basale coupée).

## [1.1.0] : 2026-12-04

**Expérimental, non certifié, sans garantie** : voir l'avertissement médical du [README](README.md).

### Ajouté
- Bouton **Alertes** (menu ☰ › RÉGLAGES, Configuration et réglages de Loop, un seul réglage) : coupe toutes les
  notifications pour 1 h, 4 h, jusqu'au lendemain 7 h ou jusqu'à réactivation, sauf les alertes d'hypo.
- **Envoyer le reste** d'un repas automatique : depuis la notification, une carte de l'écran Loop ou l'écran Repas,
  avec la taille du repas (plus petit, habituel, plus gros) ou les glucides estimés ; dose bornée par le calcul du
  moment et soumise aux verrous. Repas finalement plus petit : alerte avec le choix de couper la basale ou non.
- Détail du complément après un repas automatique (repas + correction − insuline active).
- Journal de l'insuline : statut de chaque dose (injectée, appliquée pour les basales, déclarée, non envoyée).
- Pompe vraiment suspendue signalée en tête de l'écran Loop, avec reprise en un geste et la cause dans « Échec de Loop ».

### Modifié
- « Suspendre la basale » pose une basale temporaire à 0 maintenue par Loop au lieu d'arrêter la pompe : Loop
  continue de boucler et la basale programmée reprend seule à la fin.
- Les bolus faits à part dans Loop (déclarés après un bolus au PDM, ou envoyés depuis l'écran Loop) comptent dans
  toutes les prévisions, alertes, analyses et dans l'insuline active de Gluciprote.
- La prévision IA sur 6 h reçoit les doses réelles de la pompe.

### Corrigé
- Alerte « Trop haut après le repas » envoyée alors que la glycémie était nettement sous la prévision.
- Pré-bolus fait dans Loop avant le repas ignoré par la prévision (fausses alertes d'hyper et de baisse anormale).
- Patch MedtrumKit (état « Pompe suspendue » mis en évidence), appliqué par `gluciprote/appliquer-patchs.sh`.

## [1.0.0] : 2026-11-29

Première version publique du code source. **Expérimental, non certifié, sans garantie** : voir l'avertissement
médical du [README](README.md).

### Ajouté
- Comptage des glucides et des protéines : aliments (Ciqual, Open Food Facts), recettes, photo de l'assiette,
  recherche web d'un plat, coach de repas.
- Prévision de la glycémie et rapports pour l'équipe médicale (graphiques, PDF, texte rédigé par une IA).
- Intégration à Loop (boucle ouverte et semi-fermée), capteur FreeStyle Libre via LibreLinkUp et pompe Medtrum.
- **IA au choix** : clé Claude (Anthropic) ou clé OpenAI, saisie dans l'app et rangée dans le Trousseau iOS.
- Garde-fous de dose : aucun bolus automatique, validation par Face ID, verrou global `AutomaticBolus.allowed`.
- Installation par un Mac avec Xcode ou par compilation dans le navigateur (GitHub Actions et TestFlight).
- myAir (ResMed), facultatif et non officiel : réglages techniques et identifiants saisis par l'utilisateur.

### Limites connues
- Le Browser Build n'a pas été vérifié de bout en bout avec les patchs de Gluciprote.
- Les fonctions d'IA ont été essayées avec une vraie clé par une seule personne, sans couverture complète.
- La compilation sur Mac Intel avec Xcode 26.6 reste à confirmer.
