# Journal des changements

Format inspiré de [Keep a Changelog](https://keepachangelog.com/fr/1.1.0/). Le projet suit la numérotation
sémantique à partir de la 1.0.0.

## [1.5.0] : 2026-12-28

Cette version réunit trois étapes de travail internes (104, 105 et 106). Le numéro affiché dans l'app est 3.14.9 (106).

### L'essentiel
- **Bolus duo et carré dans l'écran Repas**, et une demande de validation quand la prévision passe sous 70 mg/dL.
- **Réglages de l'algorithme figés** : le bilan du soir propose, il ne change plus rien sans votre accord.
- **Une page « Messages d'alerte »** qui réunit tous les messages, même ceux dont le son est coupé.
- **Couverture des glucides** au tableau de bord et quantité du repas habituel calculée sur vos repas déclarés.
- **Cinq écrans de suivi** : 14, 30 et 90 jours, qualité des données, traçabilité, incidents et bilans médicaux.
- **Moins de fausses demandes** de correction de l'insuline active.

### Avertissements d'usage : à lire avant d'installer
- **Logiciel expérimental, non certifié et sans garantie.** Ce n'est pas un dispositif médical. Il ne remplace ni un
  avis médical, ni une boucle fermée homologuée. Voir l'avertissement complet du [README](README.md).
- **Cette version change des règles de calcul et d'envoi d'insuline.** Une erreur de dose peut provoquer une
  hypoglycémie ou une hyperglycémie grave. Lire « Modifié » et « Limites connues » en entier.
- **N'appliquez aucun changement depuis « Réglages figés et propositions » pour l'instant.** Le retour arrière
  automatique a des défauts connus, décrits dans « Limites connues ». Ils ne concernent que les changements appliqués
  depuis cet écran.
- **Peu de recul** : au moment de sa publication, cette version est utilisée depuis moins d'une journée.
- **Débrief du soir et IA** : dès qu'une clé d'IA est enregistrée, un bilan de la journée part seul, une fois par jour
  après 22 h, vers le fournisseur de cette clé (Anthropic ou OpenAI). Il contient les glycémies, les repas, l'insuline,
  les décisions de la boucle et le prénom s'il est renseigné. C'était déjà le cas dans la 1.4.0, sans être écrit ici.
  Sans clé enregistrée, rien ne part.
- **Ne changez rien à votre traitement sans votre équipe de soins.** Les réglages (ratios, sensibilité, basale, plafonds)
  sont personnels : ne reprenez jamais ceux d'une autre personne.
- **Commencez avec une pompe simulée**, puis en boucle ouverte, avant tout envoi réel.
- **Vérifiez la pompe après chaque dose importante.** L'historique de la pompe fait foi, pas l'écran de l'app. Si une
  dose est « à vérifier », ne la refaites pas avant d'avoir contrôlé la pompe.
- **En cas de doute sur le capteur**, mesurez la glycémie au doigt avant de décider d'une dose.
- **Gardez toujours de quoi agir sans l'app** : sucre rapide, lecteur de glycémie, stylo ou seringue d'insuline et
  numéro d'urgence (15 ou 112 en France).
- **N'installez pas de mise à jour pendant un repas ou un bolus**, et ne revenez jamais à la 1.4.0 pendant un bolus duo
  ou carré. Sauvegardez vos données avant.
- **Compte Apple gratuit** : l'app cesse de s'ouvrir au bout de 7 jours. Réinstallez-la avant l'échéance.

### Ajouté

**Repas et bolus**
- **Normal, Duo ou Carré dans l'écran Repas** : un duo ou un carré se lance avec Face ID, et les glucides sont enregistrés
  avant le premier envoi. L'écran revient à Normal à chaque repas et retient la durée du carré (45 min la première fois).
- **« Je mange, repas habituel »** : un écran propose la moyenne des repas déclarés sur 60 jours pour ce moment de la
  journée. Elle se modifie pour le repas du jour, puis la dose se vérifie dans l'écran Bolus.
- **Couverture des glucides** au tableau de bord : glucides couverts par l'insuline active, glucides encore actifs, écart
  et prévision à 1 h, 2 h et 4 h. La carte n'envoie rien, son bouton ouvre l'écran Bolus.
- **Dose à confirmer réduite** : si une partie de la dose est déjà partie, seul le reste est demandé. Une carte du
  tableau de bord garde le résultat jusqu'à « J'ai vérifié ».
- **Rappels de repas avec boutons** : « Stop », « Je mange maintenant », « Je mange plus tard » (l'heure se choisit) et
  « Je ne mange pas ».
- **Dose déclarée peut-être comptée deux fois** : un guide, en haut de l'écran Log, explique comment la retirer.

**Alertes et algorithme**
- **« Messages d'alerte »** (menu et Configuration) : tous les messages de l'app, du plus récent au plus ancien, avec les
  demandes « À traiter » en haut. La liste garde 60 lignes ou 4 jours, et le journal complet s'exporte en CSV.
- **« Réglages figés et propositions »** : chaque réglage de l'algorithme avec la date de son dernier changement. Une
  proposition s'applique avec Face ID, une seule par période de 7 jours, et reste réversible. Elle est annulée si la
  glycémie reste sous 54 mg/dL pendant 15 min ou passe trois fois sous 70 mg/dL dans les 7 jours, ou si le temps dans la
  cible a perdu plus de 10 points au bout de 7 jours. Voir l'avertissement plus haut.
- **Détection des repas** : l'écran « Mode de boucle » nomme le détecteur réellement en service et dit ce qu'il manque
  pour utiliser celui que vous avez choisi. Avec un fichier de réglages calibrés, il compare les détecteurs, chiffres à
  l'appui, avant la validation par Face ID.
- **« Rétablir le bolus »** : un bolus corrigé à tort à 0 U dans l'historique se rétablit avec Face ID, seulement quand
  l'historique de la pompe prouve sa délivrance. Aucune insuline n'est envoyée.

**Suivi** (dans Configuration ; aucun de ces écrans ne modifie le traitement)
- **Suivi 14, 30 et 90 jours**, côte à côte, avec la part du temps réellement couverte par des mesures.
- **Qualité des données** : dernières mesures, périodes sans mesure et périodes où le capteur est jugé suspect.
- **Traçabilité des heures** : heure déclarée et heure de saisie de chaque repas, révisions des réglages.
- **Journal d'incidents** : ce que l'app a enregistré sur la période, avec la source de chaque ligne.
- **Bilans médicaux** saisis à la main (HbA1c, créatinine, DFG, tension…), avec un rapport à partager soi-même.
- **Recherche** : lecture de rapports (texte ou PDF) ajoutés depuis Fichiers.

**Sauvegarde**
- **Export mensuel vers un Mac** : un rappel chaque mois, avec son, et une alerte après 3 mois sans export. Le fichier ne
  contient pas les mots de passe.
- **Archivage chiffré des messages d'alerte vers un Mac**, désactivé par défaut. Le lecteur, indépendant de l'app, est
  dans [`gluciprote/archive/`](gluciprote/archive/lire-archive.py).
- **Bandeau d'échec** : l'app le dit quand l'enregistrement d'un repas échoue.

### Modifié
- **Prévision sous 70 mg/dL pendant un bolus duo, carré ou en deux parts** : l'app demande une validation par Face ID ou
  par le code de l'iPhone. Sans réponse pendant 30 min (25 min pour la première part d'un repas en deux parts), ou en cas
  de refus, le bolus est annulé et c'est annoncé. Après votre accord, la demande ne revient que si la prévision baisse
  encore de plus de 5 mg/dL.
- **Le bilan du soir n'adopte plus aucun réglage tout seul.**
- **« Plus » et « Moins »** d'un repas recalculent la dose à partir des glucides, avec les exceptions citées plus bas.
- **Échec d'un bolus** : « Réessayer » n'est proposé que si rien n'a pu partir. Si la dose est peut-être partie, l'app
  demande de vérifier la pompe.
- **Calcul simulé et pilotage réel séparés** : un repas vu par un calcul simulé ne peut plus lancer un repas automatique
  sur la pompe.
- **Bolus duo ou carré lancé depuis l'écran Repas** : le repas ne compte que les envois confirmés par la pompe.
- **Photos d'assiette** : rangées dans des fichiers à part. L'export JSON simple ne les contient plus, l'export complet
  les contient toujours.

### Corrigé
- **Fausses demandes « Corriger l'insuline active ? »** : un bolus vieux de 48 h pouvait être annoncé à 0 U, et la basale
  que la pompe suspend pendant un bolus était prise pour un écart.
- **Dose en trop après un duo ou carré lancé sans enregistrer les glucides** : si ce repas est saisi ensuite avec les
  mêmes glucides, aucune dose n'est ajoutée et c'est annoncé.
- **Clé d'IA dans le cache réseau** : elle pouvait rester en clair dans un fichier temporaire de l'app, sur l'iPhone. Ce
  cache n'est plus écrit sur le disque et l'ancien est vidé au lancement.
- **« Appliquer » une basale proposée** débranchait l'écran Bolus de confirmation jusqu'au redémarrage de Loop.
- **Second repas** : ses glucides restaient retenus si l'app était fermée pendant l'écran Bolus.
- **Fichier de dose illisible** : il est copié à part avant toute réécriture.
- **Import complet** : un mot de passe sans service est ignoré. Il pouvait effacer d'autres mots de passe du même compte.
- **Activité en direct et widget** : corrections d'affichage.

### Limites connues
Les limites de la 1.4.0 restent valables, sauf mention contraire ci-dessus.

- **Retour arrière d'un réglage** (seulement après un changement appliqué depuis « Réglages figés et propositions ») :
  - après une hypoglycémie, revenir à une avance de prébolus plus courte peut donner une part de repas plus grosse si la
    glycémie monte déjà vite ;
  - si le fichier de suivi disparaît ou devient illisible, la surveillance s'arrête sans message ;
  - si l'écriture du retour échoue, le réglage changé reste en service sans message ;
  - la surveillance relit 24 heures au plus : après une panne plus longue, une hypoglycémie peut lui échapper.
- **Décompte de 12 s d'un repas saisi** : toucher une notification à ce moment ferme l'écran et retire le bouton
  d'annulation. La dose part.
- **Passage de minuit** : une correction automatique décidée dans les dernières secondes avant minuit peut partir juste
  après, malgré l'arrêt de nuit.
- **Import complet** : il remet en service le mode de boucle, le détecteur de repas et les réglages de l'export sans
  nouvelle identification, et une copie interrompue peut laisser des données partiellement remplacées. Vérifiez ces
  trois points juste après un import.
- **Loop relancé pendant un duo ou carré** : le reste est annulé et annoncé. Un envoi en cours à ce moment est compté
  comme parti : vérifiez la pompe avant toute autre dose.
- **Bolus duo ou carré lancé depuis l'écran Bolus de Loop** : le repas compte tout le plan comme dose, même si une partie
  ne part jamais. Depuis l'écran Repas, il ne compte que les envois confirmés.
- **Repas saisi après un duo ou carré sans glucides enregistrés** : avec d'autres glucides, il n'est pas reconnu et sa dose
  s'ajoute. À l'inverse, un autre repas avec les mêmes glucides dans les 3 heures est pris pour le même : aucune dose
  n'est ajoutée et c'est annoncé.
- **Duo ou carré depuis l'écran Repas** : la dose n'est pas recalculée au lancement. Le bolus est annulé si Loop n'a pas
  refait sa prévision avec ce repas en 6 min.
- **Pompe injoignable pendant un repas en deux parts** : si la première part ne part pas, les deux sont annulées.
- **« Couper les alertes »** rend muette la demande de validation sous 70 mg/dL. Un mode Concentration peut aussi la
  retenir.
- **« Plus » et « Moins »** multiplient encore la dose pour « Je mange » plafonné par Loop, une montée hors repas, un
  repas détecté et « Reste : plus petit ou plus gros ». « Plus » peut dépasser ce que Loop recommanderait.
- **Repas habituel** : la moyenne est souvent plus haute que l'estimation basse utilisée avant. La dose proposée peut
  donc augmenter : vérifiez-la.
- **Couverture des glucides** : c'est une indication. Elle utilise le ratio des réglages, pas celui d'un ajustement
  temporaire.
- **« Rétablir le bolus »** : rétablissez les bolus un par un plutôt que tous ensemble, parce que la liste peut changer
  pendant l'identification.
- **Détecteurs CUSUM** : aucun fichier calibré n'est fourni. Sans calibrage validé sur vos propres données, la détection
  d'origine reste en service, même si vous en choisissez une autre. Un calibrage jugé moins bon reste validable.
- **Archivage** : messages d'alerte seulement, vers un Mac. Google Drive n'est pas disponible. Les messages déjà sortis
  de la liste avant l'activation ne sont pas repris. Sans le code de récupération, les archives sont illisibles.
- **Recherche** : les outils du Mac qui calculent ces rapports ne sont pas publiés.
- **Outil de rejeu (`rejeu`, sur Mac)** : sa fidélité n'atteint pas le seuil fixé. N'en tirez aucun réglage.
- **Essais** : 21 essais de repas automatique sur iPhone ne sont pas encore adaptés à un contrôle ajouté dans cette
  version. Ils échouent et ne prouvent rien. Le report d'un rappel de repas n'a pas été essayé sur un iPhone réellement
  verrouillé. Les tests qui contiennent des données de santé réelles ne sont pas publiés.

## [1.4.0] : 2026-12-22

### Avertissements d'usage : à lire avant d'installer
- **Logiciel expérimental, non certifié et sans garantie.** Ce n'est pas un dispositif médical. Il ne remplace ni un
  avis médical, ni une boucle fermée homologuée. Voir l'avertissement complet du [README](README.md).
- **Cette version change des règles de calcul et d'envoi d'insuline**, contrairement à la 1.3.0. Une erreur de dose peut
  provoquer une hypoglycémie ou une hyperglycémie grave. Lire « Modifié » et « Limites connues » en entier.
- **Ne changez rien à votre traitement sans votre équipe de soins.** Les réglages (ratios, sensibilité, basale, plafonds)
  sont personnels : ne reprenez jamais ceux d'une autre personne.
- **Commencez avec une pompe simulée**, puis en boucle ouverte, avant tout envoi réel.
- **Vérifiez la pompe après chaque dose importante.** L'historique de la pompe fait foi, pas l'écran de l'app. Si une
  dose est « à vérifier », ne la refaites pas avant d'avoir contrôlé la pompe.
- **En cas de doute sur le capteur**, mesurez la glycémie au doigt avant de décider d'une dose.
- **Gardez toujours de quoi agir sans l'app** : sucre rapide, lecteur de glycémie, stylo ou seringue d'insuline et
  numéro d'urgence (15 ou 112 en France).
- **N'installez pas de mise à jour pendant un repas ou un bolus.** Sauvegardez vos données avant.
- **Compte Apple gratuit** : l'app cesse de s'ouvrir au bout de 7 jours. Réinstallez-la avant l'échéance.

### Ajouté
- **Repas refusé par un verrou** : les glucides sont gardés, puis trois choix sont proposés : confirmer la dose entière
  avec Face ID, envoyer une part sûre puis le reste plus tard, ou annuler.
- **Carte du bolus duo ou carré** sur l'écran Loop et le Dashboard : envoyé, reste, total, prochain envoi et bouton
  « Interrompre ». La raison d'un refus est donnée avant Face ID.
- **Raison de l'attente** : quand la dose d'un repas attend, l'écran dit pourquoi (bolus en cours ou prévision qui ne
  contient pas encore le repas).
- **Réglages des alertes** : un interrupteur par alerte, un son au choix (toujours, pas la nuit, muet), le seuil de
  préalerte basse de 75 à 90 mg/dL et les seuils de la garde anti-hypo. L'alarme sous 55 mg/dL reste toujours active.
- **Doute sur le capteur** : une période suspecte peut être marquée. Elle est alors exclue des statistiques et des
  rapports.
- **Simulateur de glucides et d'insuline**, à l'heure choisie.
- **Même plat ou autre plat ?** La question est posée quand une photo est prise alors qu'un plat est déjà dans le repas.
- **Rappel** d'un repas commencé et non enregistré.

### Modifié
- **Un repas saisi est jugé sur une prévision qui contient ses glucides**, et non sur la situation d'avant la saisie.
- **La nuit ne bloque plus que les envois automatiques** : une dose décidée par la personne part à toute heure.
- **Délai annulable d'un repas saisi** : 12 s au lieu de 20 s, avec un décompte visible.
- **Bolus duo ou carré** : il part dans tous les modes de boucle, avec les contrôles de la pompe et du capteur. Tant
  qu'il est en cours, l'écran d'un repas propose 0 U.
- **Part sûre** : si le premier envoi ne part pas, tout le plan est annulé et annoncé.
- **Face ID fermé sans confirmer** : le repas automatique s'arrête et c'est annoncé.
- **Insuline active inconnue** : elle n'est plus comptée comme 0. Une glycémie au doigt est demandée après 5 min.
- **Glycémie qui se stabilise après une baisse** : la basale est coupée avec un message, sans son.
- **Repas saisi avant le premier calcul de Loop** depuis l'ouverture de l'app : la dose attend ce calcul.
- **Glycémie au doigt** : rien ne réagit avant la validation de la valeur.

### Corrigé
- **Identification indisponible** : Loop la comptait comme réussie. Aucune insuline n'est plus envoyée dans ce cas.
- **Calculs de Loop non transmis** : quand un écran avait déjà calculé la prévision, l'algorithme et les envois
  programmés n'étaient pas prévenus. Des propositions ou des envois peuvent donc être plus fréquents qu'avant.
- **Bolus duo ou carré qui ne partait pas sans le dire** : une alerte donne maintenant la raison du retard.
- **« Je mange »** : la vraie saisie faite dans les 3 h remplace l'estimation au lieu de s'y ajouter.
- « Interrompre » et « Annuler tous les bolus » étaient sans effet depuis l'écran Loop.
- L'écran Repas pouvait faire planter l'app à l'ouverture sur un iPhone.
- La reconnexion à la pompe reste demandée à iOS quand l'app est suspendue.

### Limites connues
- **Repas pendant un autre bolus, en boucle ouverte ou semi-fermée** : il est refusé avec une alerte, il n'attend pas. Il
  en va de même pour deux bolus de suite depuis l'écran Loop.
- **Dose proposée par l'app puis mise en attente** : elle est recalculée au départ avec l'insuline active et peut donc
  être plus faible que la dose affichée. Une dose tapée à la main part telle quelle.
- **App rouverte pendant un bolus, puis repas saisi** : après 5 min d'attente, la dose peut être abandonnée avec une
  annonce. Vérifiez alors ce que la pompe a injecté.
- **Bolus duo ou carré interrompu** : le repas compte tout le plan comme dose, même si une partie ne part jamais.
- **App fermée de force dans les 2 min après le lancement d'un plan** : l'alerte de retard peut ne pas partir.
- **Estimations par photo** : les glucides estimés par l'IA peuvent être faux. Relisez-les avant toute dose.
- **Essais manuels non faits** : « Annuler tous les bolus », la question « même plat ou autre plat ? » et la sélection
  d'une quantité au toucher.
- **Tests automatiques** : trois essais de Loop échouent encore sur un iPhone, sans lien avec cette version. Les tests
  qui contiennent des données de santé réelles ne sont pas publiés.

## [1.3.0] : 2026-12-21

**Expérimental, non certifié, sans garantie** : voir l'avertissement médical du [README](README.md). Cette version
ne change aucune règle de calcul ni d'envoi d'insuline. Elle améliore surtout la lecture des alertes, des repas et
de la pompe. Les nouvelles règles autour des repas détectés restent en simulation.

### Ajouté
- **Page unique des alertes** : seuils d'alerte et alertes programmées réunis sur une seule page, accessible depuis
  l'accueil et le menu. Les seuils fixés dans le code sont affichés en lecture seule, avec leur origine.
- **Lien de relecture des alertes** : les messages déjà couverts par une alerte de prévision active ne sont pas
  affichés en double.
- **Repas proches dans le journal** : à la saisie ou à la correction d'un repas, les repas enregistrés dans la même
  fenêtre de temps sont affichés, pour décider entre corriger un repas existant et ajouter un nouvel apport.
- **Revue de la pompe** : la vérification de la pompe sépare l'écart prioritaire, les écarts en attente de réponse
  et l'historique. Une réponse n'est acceptée que pour un écart unique encore en attente.
- **Contrat de données du repas détecté** : structure validée (origine, heure, glucides estimés, dose visée,
  historique suffisant ou non) qui ne prescrit ni calcul, ni envoi, ni autorisation de dose.
- **Tests de rejeu** : historique des repas, photos de repas, horaires d'import, sécurité hors repas, revue de la
  pompe et cinq scénarios de la version, plus un schéma Xcode dédié.

### Modifié
- L'insuline active n'est jamais affichée en négatif (écran principal, Dashboard, activité en direct, widget et
  montre). C'est une règle d'affichage seulement : les calculs gardent la valeur signée.
- Carte « En ce moment » du Dashboard resserrée, avec le pourcentage dans la cible du jour, l'heure du dernier
  changement de basale et la dernière injection.
- L'interrupteur des alertes quitte le menu latéral pour la page des alertes.
- Le texte des notifications de dose n'affiche plus d'insuline active négative.

### Corrigé
- Plusieurs tests de Loop (envoi des doses, algorithme, bolus simple, vérification de la pompe) ont été remis en
  accord avec les protections de Gluciprote, sans assouplir ces protections.

### Limites connues
- Le toucher, la prise de vue réelle et la reprise avec une pompe et un capteur physiques n'ont pas été vérifiés
  par les tests automatiques.
- Les règles de traitement d'un repas détecté sans saisie ne sont pas activées : elles restent à documenter avec
  l'équipe médicale avant toute activation.
- Les tests unitaires de Gluciprote publiés ne couvrent que les fonctions de cette version et de la précédente.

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
