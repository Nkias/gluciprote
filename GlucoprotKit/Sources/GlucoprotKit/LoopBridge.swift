import SwiftUI
import UIKit

/// Réponse de Loop à une correction de repas.
public enum LoopEditResult: Equatable {
    /// Fait ; `syncID` : l'identifiant de l'entrée ou de la dose après remplacement.
    case done(syncID: String?)
    /// Lecture réussie, mais l'entrée ou la dose n'est plus dans Loop (supprimée à la main, ou trop ancienne).
    case notFound
    /// Refus ou lecture impossible : à retenter.
    case failed
}

/// Corrections de repas reportées dans Loop (`LoopMealSync`). Aucune ne retire d'insuline.
@MainActor
public protocol LoopMealCorrecting: AnyObject {
    /// Corrige une entrée de glucides de Loop (repas modifié dans Gluciprote).
    func replaceCarbs(syncID: String, carbs: Double, date: Date) async -> LoopEditResult

    /// Supprime une entrée de glucides de Loop (repas supprimé dans Gluciprote).
    func deleteCarbs(syncID: String) async -> LoopEditResult

    /// Remplace une dose notée à la main (`logBolus`) par une dose non nulle. Jamais un bolus de la pompe.
    func replaceManualDose(syncID: String, units: Double, date: Date) async -> LoopEditResult

    /// Retire une dose notée à la main (`logBolus`) : repas supprimé, bolus pas injecté. Jamais un bolus de la pompe.
    func deleteManualDose(syncID: String) async -> LoopEditResult
}

/// V106 : ce que le tableau de bord sait, confié à Loop pour la ligne « couverts, actifs, écart ».
public struct CoverageRequest: Sendable {
    public var glucose: Double?
    public var glucoseDate: Date?
    /// Prévision de l'algorithme qui pilote, en mg/dL.
    public var forecast: [(date: Date, mgdl: Double)]
    /// Écart moyen mesuré (mg/dL) par horizon en minutes.
    public var measuredErrors: [Int: Double]
    public var rangeLow: Double
    public var rangeHigh: Double
    /// Unité affichée : facteur depuis les mg/dL, libellé et décimales.
    public var unitFactor: Double
    public var unitLabel: String
    public var unitDigits: Int

    public init(glucose: Double?, glucoseDate: Date?, forecast: [(date: Date, mgdl: Double)], measuredErrors: [Int: Double],
                rangeLow: Double, rangeHigh: Double, unitFactor: Double, unitLabel: String, unitDigits: Int) {
        self.glucose = glucose; self.glucoseDate = glucoseDate; self.forecast = forecast
        self.measuredErrors = measuredErrors; self.rangeLow = rangeLow; self.rangeHigh = rangeHigh
        self.unitFactor = unitFactor; self.unitLabel = unitLabel; self.unitDigits = unitDigits
    }
}

/// V106 : textes prêts à afficher (calculés dans LoopV4Kit).
public struct CoverageInfo: Equatable, Sendable {
    public var line: String?
    public var horizons: [String]
    public var verdict: String
    public var suggestion: String?
    public var notes: [String]
    public var offersBolusScreen: Bool

    public init(line: String?, horizons: [String], verdict: String, suggestion: String?, notes: [String],
                offersBolusScreen: Bool) {
        self.line = line; self.horizons = horizons; self.verdict = verdict; self.suggestion = suggestion
        self.notes = notes; self.offersBolusScreen = offersBolusScreen
    }
}

/// Carte « Déjeuner : 4,5 U d'après tes habitudes » de l'écran principal (v98).
public struct HabitualMealCardInfo: Equatable, Sendable {
    public var id: UUID
    public var text: String
    public var units: Double
    /// Surplus au-delà du plafond, jamais envoyé seul.
    public var surplus: String?
    public init(id: UUID, text: String, units: Double, surplus: String?) {
        self.id = id; self.text = text; self.units = units; self.surplus = surplus
    }
}

/// (V104) Calcul de la dose habituelle à l'alerte : Loop le refait avec des glucides multipliés (« Plus », « Moins »).
public struct HabitualDoseBasis: Equatable, Sendable {
    public var carbs: Double
    public var carbRatio: Double
    public var correctionUnits: Double
    public var deductedInsulin: Double
    public var step: Double
    public var maxBolus: Double?
    public init(carbs: Double, carbRatio: Double, correctionUnits: Double, deductedInsulin: Double, step: Double,
                maxBolus: Double?) {
        self.carbs = carbs; self.carbRatio = carbRatio; self.correctionUnits = correctionUnits
        self.deductedInsulin = deductedInsulin; self.step = step; self.maxBolus = maxBolus
    }
}

/// Le connecteur réel partage les décisions du jour avec l’écran de prévision.
@MainActor
public protocol MealReminderBridge: AnyObject {
    func reminderChange(_ moment: PreBolusHabit.Moment, day: Date) -> MealChangeRequest?
    func stopHabitualReminder(_ moment: PreBolusHabit.Moment, at meal: Date) async -> String
}

/// Ce que Glucoprot demande à Loop. Implémenté dans l'app Loop (`GlucoprotLoopConnector`),
/// pour que GlucoprotKit ne dépende pas de LoopKit.
@MainActor
public protocol GlucoprotLoopBridge: LoopMealCorrecting, LoopMealLogging {
    /// Repas détectés par le détecteur Kalman + CUSUM de Loop depuis `since` (observation seule).
    func mealDetections(since: Date) -> [DetectedMealInfo]

    /// Une pompe est connectée dans Loop et transmet : c'est Loop qui envoie le bolus.
    var isPumpConfigured: Bool { get }

    /// Loop pilote une vraie pompe (pas le PDM, pas le simulateur) : l'écran Loop ne peut pas être masqué.
    var pilotsRealPump: Bool { get }

    /// « Aucune », « Connectée » ou « Sans données (pas de patch ?) ».
    var pumpStatus: String { get }

    /// État des appareils lu dans Loop, en lecture seule (basale, dernière boucle, réservoir, patch, capteur). nil : indisponible.
    func deviceSnapshot(now: Date) -> LoopDeviceSnapshot?

    /// Carte « Bolus duo » ou « Bolus carré » de Loop, la même que sur l'écran Loop. nil : rien à montrer.
    @MainActor func splitBolusCard(now: Date) -> AnyView?

    /// Cartes « Dose réduite » (une partie de la dose à confirmer était déjà partie). nil : rien à montrer.
    @MainActor func reducedDoseCard(now: Date) -> AnyView?

    /// Qui pilote la pompe, en clair : « PDM ou app Medtrum », ou « Loop · » suivi du nom de l'algorithme choisi.
    var pumpPilotSummary: String { get }

    /// Algorithme choisi pour piloter la pompe : « loop-origine », « sur-mesure » ou « trio » (même pompe sur le PDM).
    var pumpPilotAlgorithmID: String { get }

    /// Qui pilotait la pompe entre deux dates (mode de boucle et algorithme), pour la bande « Boucle » du Suivi.
    func pilotHistory(start: Date, end: Date) -> [PilotPeriod]

    /// Prévision sur mesure calculée dans Loop avec toutes les doses de Loop (mg/dL), nil si elle a plus de 15 min.
    var customForecastFromLoop: [(date: Date, mgdl: Double)]? { get }

    /// « Capteur défaillant » déclaré par l'utilisateur : début de la déclaration en cours, nil sinon. Tant qu'elle
    /// tient, Loop est en boucle ouverte (aucun bolus ni basale automatique) et sa garde anti-hypo ne lit plus le
    /// capteur : la glycémie se saisit à la main. Elle ne tombe jamais seule ; la lever remet le mode choisi.
    var sensorFaultySince: Date? { get }
    /// Nom du mode de boucle qui reviendra quand le capteur sera déclaré rétabli (« Fermée », par exemple).
    var modeAfterSensorFault: String { get }
    func setSensorFaulty(_ faulty: Bool)

    /// Redirige vers le seul écran où cela se change : Loop › Réglages › Mode de boucle (pilote de la pompe,
    /// algorithme, mode). Gluciprote ne duplique pas ce réglage.
    func presentPumpPilotSettings()

    /// Ouvre l'écran de bolus de Loop avec les glucides du repas et le bolus choisi dans Repas,
    /// prérempli. Loop affiche sa propre recommandation et envoie la dose à la pompe après confirmation.
    /// `completion` reçoit nil si l'écran a été fermé sans rien enregistrer, sinon le bolus
    /// demandé à la pompe (0 si les glucides ont été enregistrés sans bolus), et l'identifiant de
    /// l'entrée de glucides créée dans Loop (`LoopCarbEntry.id`, nil si inconnu). `detail` : le calcul en clair
    /// (« repas 5,16 U + correction 1,6 U − insuline active 1,61 U = 5,1 U »), montré quand Loop a déjà envoyé une
    /// partie du repas (04/12/2026).
    func presentBolus(carbs: Double, bolus: Double, date: Date, foodType: String, detail: String?,
                      completion: @escaping @MainActor (_ bolus: Double?, _ carbEntryID: UUID?) -> Void)

    /// R10 : « Oui, c'est un second repas » : écran Bolus avec les vrais glucides (jamais 0 g à la place des glucides) et
    /// la dose imposée telle quelle, même si Loop recommande autre chose.
    func presentSecondMealBolus(carbs: Double, bolus: Double, date: Date, foodType: String,
                                completion: @escaping @MainActor (_ bolus: Double?, _ carbEntryID: UUID?) -> Void)

    /// Ouvre l'écran de bolus de Loop sans glucides (bolus de correction), exactement celui du bouton bolus
    /// de l'écran Loop : mêmes verrous, même confirmation. Rien n'est écrit dans Gluciprote : la dose
    /// remonte dans Journée par `insulinDeliveries` (`CorrectionBoluses`).
    func presentCorrectionBolus()

    /// « Je mange » (06/12/2026) : ouvre l'écran « Je mange » de Loop (choix du repas), comme le lien `Loop://je-mange`.
    /// N'envoie aucune insuline : la suite passe par l'écran Bolus de Loop et Face ID.
    func presentAnnouncedMeal()

    /// Dose de l'heure du repas d'après les habitudes (v98) : la proposition en cours, pour la carte de l'écran principal.
    /// nil : aucune proposition valable (semi-fermée seulement).
    func habitualMealCard() -> HabitualMealCardInfo?
    /// « Plus » (×1,3) ou « Moins » (×0,7) sur les glucides, puis même calcul (V104) : change seulement la dose proposée ; `completion` reçoit nil, ou la raison du refus.
    func rescaleHabitualMeal(more: Bool, completion: @escaping (String?) -> Void)
    /// « Valider » : même chemin que la notification, Loop s'ouvre, revérifie les verrous et demande Face ID.
    func validateHabitualMeal()

    /// Semi-fermée et fermée (décision du 19/11/2026) : dose de repas PROPOSÉE à valider dans Loop (carte et
    /// notification « Valider » / « Refuser »), pour un repas saisi ou à l'heure habituelle d'un repas, même sous
    /// 120 mg/dL. `units` : dose calculée par Gluciprote. Sans effet en boucle ouverte ; seule la validation fait
    /// partir la dose (et seulement si Loop pilote la pompe).
    func proposeMealBolus(units: Double, reason: String)

    /// Même chose, valable jusqu'à 30 min après `mealTime` (heure du repas ; nil : heure de la saisie), 29/11/2026.
    /// Sans réponse par défaut (V104) : un pont qui l'oublie ne compile pas. `basis` : calcul de la dose habituelle.
    func proposeHabitualReminder(units: Double, reason: String, mealTime: Date, basis: HabitualDoseBasis?)
    func proposeMealBolus(units: Double, reason: String, mealTime: Date?, basis: HabitualDoseBasis?)

    /// Repas automatique (29/11/2026) : à l'heure de l'alerte de repas, Loop envoie la dose estimée en plusieurs fois
    /// (40 %, puis le reste quand la glycémie monte) ; fermée : envoyée seule ; semi-fermée : chaque envoi proposé à
    /// valider. Vrai si Loop prend le repas en charge maintenant (sinon : proposition ordinaire).
    var automaticMealDosing: Bool { get }

    /// Lance le repas automatique. Loop revérifie tout ; s'il ne peut pas démarrer, il propose la dose à valider.
    func startAutomaticMeal(units: Double, carbs: Double, moment: String, mealTime: Date, reason: String,
                            basis: HabitualDoseBasis?)
    /// V106 : ligne « couverts, actifs, écart » et prévision du tableau de bord. Lecture seule ; nil : pas de Loop.
    func coverageInfo(_ request: CoverageRequest) async -> CoverageInfo?

    /// Unités déjà envoyées par Loop pour un repas automatique récent (01/12/2026), nil : aucun.
    var recentAutomaticMealUnits: Double? { get }

    /// R8b : vrai uniquement en fermée, jamais en semi-fermée. Valeur sûre par défaut : faux.
    var enteredMealClosedLoop: Bool { get }
    /// Épisode réellement en cours, distinct de la capacité `automaticMealDosing`.
    var enteredMealActiveEpisode: Bool { get }
    /// rouvre l'épisode « Je mange » clos « dose complète » depuis moins de 3 h pour que la saisie le reprenne.
    func reopenAnnouncedMealForEntry() -> Bool
    /// `carbs` : glucides du repas, pour que Loop recalcule la dose si elle doit attendre la fin d'un bolus en cours.
    /// `unitsIndicated` : l'utilisateur a indiqué la dose lui-même ; Loop l'envoie entière, sans découpage ni recalcul.
    func sendEnteredMeal(units: Double, carbs: Double, mealDate: Date, requestID: UUID, unitsIndicated: Bool,
                         completion: @escaping @MainActor (Bool, String) -> Void)
    /// V104 : duo ou carré lancé depuis l'écran Repas. `since` : heure de l'appui (nil : simple affichage).
    func splitMealCheck(choice: MealSplitChoice, units: Double, carbs: Double, durationMinutes: Int,
                        since: Date?) async -> SplitMealCheck
    /// nil : Face ID ou code réussi. Sinon le texte à afficher, rien ne part.
    func authenticateSplitMeal(_ reason: String) async -> String?
    /// nil : plan lancé. Sinon la raison. `generation` : celle du contrôle fait à l'appui.
    func startSplitMeal(choice: MealSplitChoice, units: Double, durationMinutes: Int, requestID: UUID,
                        since: Date, generation: Int) async -> String?
    /// (V104) Repas enregistré alors qu'un duo ou carré a déjà été lancé pour lui depuis l'écran Bolus : ce plan devient sa dose.
    /// Rend le texte à afficher ; nil : aucun plan pour ce repas.
    func mealCoveredBySplitBolus(carbs: Double, mealID: UUID) -> String?
    /// Point 65 : état d'une dose mise en attente par Loop pendant un bolus en cours (lu après `automaticMealDeliveryDidChange`).
    func heldEnteredMeal(requestID: UUID) -> HeldEnteredMeal
    /// Point 65 : Gluciprote renonce à la dose en attente (annulation, refus) : Loop l'abandonne, aucune insuline.
    func cancelHeldEnteredMeal(requestID: UUID)
    /// Glucides de ce repas écrits dans Loop : la dose qui attendait une prévision les contenant peut être jugée (V103).
    func enteredMealCarbsWritten(requestID: UUID)
    func incorporateEnteredMeal(totalUnits: Double, mealDate: Date, carbEntryID: UUID,
                                completion: @escaping @MainActor (Bool) -> Void)
    var automaticMealDelivery: (episodeID: UUID, carbEntryIDs: [UUID], deliveredUnits: Double?)? { get }
    /// Dose réelle du reste prévu après la reprise d'une saisie (0 : aucun envoi) ; nil : inconnue.
    var enteredRemainderPlan: Double? { get }
    /// État du reste d'un repas saisi après les 12 s, avec la vraie raison d'une attente ; `settled` : plus rien ne changera.
    var enteredRemainderStatus: (text: String, settled: Bool)? { get }
    /// R10 : compte à rebours de 12 s d'un repas saisi, début (`true`) et fin (`false`) : Loop suspend alors ses envois automatiques.
    func enteredMealCountdown(began: Bool)
    /// R10 : reste d'une saisie au-delà du plafond d'épisode, à valider avec Face ID dans l'écran Bolus de Loop.
    var automaticMealSurplus: Double? { get }
    /// R10 : dose confirmée par la pompe pour un repas saisi (hors épisode), nil : inconnue ou pas encore confirmée.
    func enteredMealDelivered(requestID: UUID) -> Double?
    /// Notification émise après chaque résultat de pompe et changement d'épisode.
    var automaticMealDeliveryDidChange: Notification.Name? { get }
    /// Réutilise le remplacement des glucides estimés de l'annonce côté Loop.
    func saveEnteredAutomaticMealCarbs(_ carbs: Double, date: Date, foodType: String) async
        -> (saved: Bool, carbEntryID: UUID?)

    /// L4-T2 : entrée de glucides estimés du repas automatique en cours, encore remplaçable (épisode actif, aucune saisie
    /// de l'utilisateur dedans) ; nil sinon. Seule cette entrée peut être `estimatedByApp`.
    var replaceableEstimatedCarbID: UUID? { get }
    /// Remplace UNIQUEMENT l'estimation ci-dessus ; jamais d'ajout : `saved` est faux si elle n'est plus remplaçable.
    func replaceEstimatedMealCarbs(_ carbs: Double, date: Date, foodType: String) async -> (saved: Bool, carbEntryID: UUID?)
    /// Repas oublié : toutes les estimations de glucides de l'app encore dans Loop (épisode en cours et liste protégée),
    /// relues dans Loop depuis `start`. Tableau vide : aucune. nil : Loop ou l'état de l'app sont illisibles (rien ne doit être ajouté).
    func appEstimatedCarbEntries(since start: Date) async -> [LoopCarbEntry]?
    /// Remplace ces estimations (et elles seules) par une seule entrée de glucides : une est remplacée, les autres retirées.
    /// Jamais d'insuline. `saved` est faux si rien n'a été écrit.
    func removeAppEstimate(_ id: UUID) async -> Bool
    /// Écrit la nouvelle entrée de glucides (après retrait de toutes les estimations). Jamais d'insuline.
    func writeReplacementCarbs(_ carbs: Double, date: Date, foodType: String) async -> (saved: Bool, carbEntryID: UUID?)

    /// « Envoyer le reste » d'un repas automatique (04/12/2026) : fenêtre de Loop (taille du repas ou glucides
    /// estimés, dose calculée, Face ID).
    func presentAutoMealRemainder()

    /// Repas finalement plus petit que ce que Loop a envoyé (04/12/2026), « Couper la basale » choisi : Loop met la
    /// basale à 0 le temps de retirer `units` (30 min à 2 h). Renvoie le message à afficher.
    func suspendBasalForExcess(units: Double) async -> String

    /// Bouton « Alertes » de Loop (04/12/2026), repris dans Configuration : tout coupé sauf l'hypo. `alertsMuteStatus` :
    /// nil si les alertes sont actives, sinon « Coupées jusqu'à 23:00 ». `alertsMuteChoices` : (id, libellé) des
    /// durées ; vide quand Loop ne gère pas le bouton.
    var alertsMuteStatus: String? { get }
    var alertsMuteChoices: [(id: String, label: String)] { get }
    func muteAlerts(choice: String)
    func unmuteAlerts()

    /// Règles de la garde anti-hypo de Loop (`HypoGuard`, LoopV4Kit), en lecture seule dans Alertes › Alertes programmées :
    /// les valeurs viennent des constantes de la garde, jamais recopiées ici. Vide quand Loop n'a pas de garde.
    var hypoGuardRules: [HypoGuardRuleLine] { get }
    /// Réglages de la garde anti-hypo et du seuil de prévision basse (V103). nil : Gluciprote seule, sans garde.
    func hypoGuardSettingsView() -> AnyView?
    /// Bolus duo et carré : lancement et réglages, en tête de la page Alertes (V103, A3).
    func splitBolusSettingsView() -> AnyView?

    /// Page « Activité en direct » de Loop (limites haute et basse de l'écran verrouillé), ouverte depuis Alertes ›
    /// Seuils d'alerte. nil : Gluciprote seule n'a pas cette page.
    func liveActivitySettingsView() -> AnyView?
    func pumpReviewSection(focus: String?) -> AnyView?
    var pendingPumpReviews: Int { get }
    /// (V106) Fiches d'écart de pompe qui attendent encore une réponse, par identifiant : leur demande reste dans
    /// « À traiter » de la page « Messages d'alerte ». nil : journal de Loop inconnu (Gluciprote seule).
    var awaitingPumpReviewIDs: Set<String>? { get }

    /// Sécurité levée : sans pompe, Loop calcule quand même sa prévision, en supposant délivrée
    /// la basale de ses Réglages thérapeutiques. Désactivé par défaut.
    var predictionWithoutPump: Bool { get set }

    /// Boucle fermée active : Loop règle lui-même la basale, une basale temporaire manuelle serait écrasée.
    var isClosedLoopEnabled: Bool { get }

    /// Réglages thérapeutiques actuellement enregistrés dans Loop.
    func therapy() -> LoopTherapy

    /// Appelé quand les réglages thérapeutiques changent dans Loop (Réglages › Réglages thérapeutiques).
    var onTherapyChange: (() -> Void)? { get set }

    /// Ouvre les réglages de Loop : le seul endroit où les réglages du traitement (basale, ratio, sensibilité,
    /// cible, sécurités) se modifient. Gluciprote les lit et n'écrit jamais dans Loop ni dans la pompe.
    func presentTherapySettings()

    /// Avec pompe : envoie une basale temporaire (durée 0 : l'annule). Renvoie le message d'erreur, nil si la pompe l'a acceptée.
    func setTempBasal(unitsPerHour: Double, duration: TimeInterval) async -> String?

    /// Sans pompe : enregistre les glucides dans Loop, sans bolus. `carbEntryID` : l'entrée créée (`LoopCarbEntry.id`).
    func addCarbs(_ carbs: Double, date: Date, foodType: String) async -> (saved: Bool, carbEntryID: UUID?)

    /// Note dans Loop une dose déjà injectée (stylo, ou hors de l'app), sans rien envoyer à la pompe.
    /// Renvoie le syncIdentifier de la dose notée, nil si Loop l'a refusée.
    @discardableResult
    func logBolus(units: Double, date: Date) async -> String?

    /// Activité en direct de Loop (son îlot), le réglage de Loop › Paramètres › Gestion des alertes › Activité en direct.
    var liveActivityEnabled: Bool { get set }

    /// Insuline encore active selon Loop, en U. `nil` si Loop ne la connaît pas.
    func insulinOnBoard() async -> Double?

    /// Glycémies du capteur connues de Loop, en mg/dL.
    func glucoseSamples(since start: Date) async -> [(date: Date, mgdl: Double)]

    /// Insuline délivrée sur la période : bolus et basale (programmée ou temporaire), selon Loop.
    func insulinDeliveries(start: Date, end: Date) async -> [InsulinDelivery]

    /// Glucides saisis dans Loop depuis `start` et jamais écrits dans Santé par Loop. Gluciprote écarte
    /// ceux de ses repas (`LoopCarbMatching`) avant de les écrire dans Santé.
    func loopCarbEntries(since start: Date) async -> [LoopCarbEntry]

    /// Export complet de Loop et de Gluciprote (Sauvegarde › Changement de compte Apple), nil : section masquée.
    var fullBackup: LoopFullBackup? { get }

    /// Loop v4 : l'utilisateur fait lui-même ses bolus de repas (boucle ouverte, semi-fermée, ou Loop qui ne délivre
    /// rien, pompe sur le PDM) : l'alerte « c'est l'heure du bolus » et son filet de sécurité partent.
    var userGivesMealBoluses: Bool { get }

    /// Loop v4 : heures habituelles des repas principaux pour le type du jour de `now` (semaine ou week-end).
    func preBolusHabits(now: Date) -> [PreBolusHabit]

    /// Loop v4 : repas habituels attendus dans les 4 h qui suivent `now`, avec les doses que l'algorithme prévoit
    /// (graphe de l'écran Principal). Affichage seul.
    func expectedMeals(now: Date) -> [ExpectedMealInfo]

    /// Loop v4 : l'utilisateur saute ou diffère un repas principal du jour de `day`, ou le rétablit. Un repas sauté
    /// ne reçoit ni pré-bolus, ni dose de repas, ni alerte « c'est l'heure du bolus » ce jour-là.
    func changeMeal(_ moment: PreBolusHabit.Moment, on day: Date, to change: MealChangeRequest)

    /// Loop ne délivre pas lui-même (pompe simulée ou absente) : un bolus fait au PDM ou au stylo s'y note à la main.
    var recordsDosesOnly: Bool { get }

    /// Rapport pour l'équipe médicale (v98) : chiffres de Loop entre deux dates (insuline par origine, pompe, repas,
    /// réglages, événements, limites) et journées détaillées pour les jours de `detailedDays` (débuts de jour).
    /// nil : Loop ne fournit rien (rapport de Gluciprote seul). Lecture seule, rien n'est envoyé ni modifié.
    func careReportLoopData(from: Date, to: Date, detailedDays: Set<Date>) async -> CareReportLoopData?

    /// Sensibilité et cible de Loop à l'heure donnée (mg/dL), pour le simulateur seulement ; nil : non fournies.
    func hourTherapy(at date: Date) -> LoopHourTherapy?
}

/// Réglages thérapeutiques de Loop, en mg/dL. Calculés depuis la Configuration de Gluciprote.
public struct LoopTherapy: Codable, Equatable {
    public struct BasalItem: Codable, Equatable {
        public var startMinutes: Int
        public var unitsPerHour: Double

        public init(startMinutes: Int, unitsPerHour: Double) {
            self.startMinutes = startMinutes
            self.unitsPerHour = unitsPerHour
        }
    }

    /// Ratio (g de glucides pour 1 U) par plage horaire, trié, la première à minuit ; nil : inconnu.
    /// Une seule plage : un ratio toute la journée.
    public var carbRatios: [RatioItem]?
    /// mg/dL de baisse pour 1 U.
    public var sensitivity: Double?
    public var target: Double?
    public var preMealTarget: Double?
    public var workoutTarget: Double?
    public var suspendThreshold: Double?
    public var maxBolus: Double?
    public var maxBasalRate: Double?
    /// Valeur brute d'ExponentialInsulinModelPreset.
    public var insulinModel: String?
    /// Programme de basale sur 24 h ; vide : aucun.
    public var basal: [BasalItem] = []
    /// Historique daté des réglages d'insuline de Loop (durée d'action, pic, délai) : la seule source de la durée.
    /// Lu seulement (Loop → Gluciprote) ; nil quand Gluciprote envoie ses réglages.
    public var insulinActions: [InsulinActionEntry]?

    public struct RatioItem: Codable, Equatable {
        public var startMinutes: Int
        public var gramsPerUnit: Double

        public init(startMinutes: Int, gramsPerUnit: Double) {
            self.startMinutes = startMinutes
            self.gramsPerUnit = gramsPerUnit
        }
    }

    public init() {}
}

/// Période pendant laquelle un même mode de boucle et un même algorithme pilotaient la pompe.
public struct PilotPeriod: Hashable {
    public let start: Date
    public let end: Date
    /// « PDM », « Boucle ouverte », « Fermée · Gluciprote »…
    public let label: String

    public init(start: Date, end: Date, label: String) {
        self.start = start
        self.end = end
        self.label = label
    }
}

/// Un bolus, ou un segment de basale à débit constant.
public struct InsulinDelivery: Identifiable, Hashable {
    public enum Kind: Hashable {
        case bolus
        case basal
    }

    public let id = UUID()
    public let kind: Kind
    public let start: Date
    public let end: Date
    /// Unités délivrées (bolus, ou total du segment de basale).
    public let units: Double
    /// Débit en U/h (basale) ; 0 pendant une suspension.
    public let unitsPerHour: Double
    /// Unités comptées par la prévision, comme dans Loop : le bolus entier, et pour la basale l'écart au programme
    /// (négatif pendant une baisse ou une coupure, 0 pour la basale programmée). nil : inconnu.
    public let netUnits: Double?
    /// syncIdentifier de la dose dans Loop (celui que renvoie `logBolus`) ; nil si inconnu.
    public let syncIdentifier: String?
    /// Bolus envoyé par Loop de lui-même (boucle fermée, micro-bolus) : jamais un bolus de correction saisi.
    public let automatic: Bool
    /// Faite ou déclarée par l'utilisateur (PDM, stylo, coupure déclarée, basale validée « à faire sur le PDM ») :
    /// vraiment reçue même quand la pompe de Loop est simulée (v94).
    public let declared: Bool

    public init(kind: Kind, start: Date, end: Date, units: Double, unitsPerHour: Double, netUnits: Double? = nil,
                syncIdentifier: String? = nil, automatic: Bool = false, declared: Bool = false) {
        self.kind = kind
        self.start = start
        self.end = end
        self.units = units
        self.unitsPerHour = unitsPerHour
        self.netUnits = netUnits
        self.syncIdentifier = syncIdentifier
        self.automatic = automatic
        self.declared = declared
    }
}

/// Repas détecté par le détecteur Kalman + CUSUM de Loop (observation, 05/12/2026) : début estimé, heure de la
/// détection, glucides estimés. Vide dans Gluciprote seule.
public struct DetectedMealInfo: Hashable, Sendable {
    public let start: Date
    public let detectedAt: Date
    public let carbs: Double

    public init(start: Date, detectedAt: Date, carbs: Double) {
        self.start = start
        self.detectedAt = detectedAt
        self.carbs = carbs
    }
}

/// Glucides enregistrés dans Loop (hors repas de Gluciprote).
public struct LoopCarbEntry: Hashable {
    public var id: UUID
    public var date: Date
    public var grams: Double

    public init(id: UUID, date: Date, grams: Double) {
        self.id = id
        self.date = date
        self.grams = grams
    }
}

private struct LoopBridgeKey: EnvironmentKey {
    static let defaultValue: GlucoprotLoopBridge? = nil
}

extension EnvironmentValues {
    var loopBridge: GlucoprotLoopBridge? {
        get { self[LoopBridgeKey.self] }
        set { self[LoopBridgeKey.self] = newValue }
    }
}

/// Point d'entrée de Glucoprot dans l'app Loop : un écran par onglet, tous sur les mêmes données.
/// Les onglets appartiennent à Loop (`GlucoprotTabBarController`) : il recopie l'onglet affiché
/// dans `selectedTab` et suit `onTabRequest` quand un écran demande à changer d'onglet.
@MainActor
public final class Glucoprot {
    public enum Screen: CaseIterable {
        case meal, dashboard, day, trends, foods, advice, analysis, settings, trio

        var tab: AppNavigation.Tab {
            switch self {
            case .meal: .meal
            case .dashboard: .dashboard
            case .day: .day
            case .trends: .trends
            case .foods: .foods
            case .advice: .advice
            case .analysis: .analysis
            case .settings: .settings
            case .trio: .trio
            }
        }
    }

    /// Toute première ouverture dans Loop : aucun fichier Gluciprote avant la création du `Store` (déclaré avant lui,
    /// donc évalué avant). Le suivi du diabète part alors coupé ; il s'active dans la Configuration.
    private let firstOpening = !FileManager.default.fileExists(atPath: Store.fileURL.path)
    let store = Store()
    let libre = LibreService.shared
    let navigation = AppNavigation()
    /// Alertes de prévision (bandeau et notifications), vérifiées toutes les 5 min tant que Loop tourne.
    let monitor = AlertMonitor()
    /// Réglages thérapeutiques recopiés entre Gluciprote et Loop, dans les deux sens.
    let therapySync = LoopTherapySync()
    /// Écriture dans Santé (Configuration › Santé).
    lazy var health = HealthSync(store: store)
    var refreshingMealAlerts = false
    var repeatMealRefresh = false
    let bridge: GlucoprotLoopBridge

    /// Instance de l'app, pour ouvrir les réglages Glucoprot depuis ceux de Loop.
    public private(set) static weak var shared: Glucoprot?

    /// Appelé quand un écran demande un autre onglet (Conseils vers Repas, Repas vers Journée).
    /// nil : l'onglet Loop.
    public var onTabRequest: ((Screen?) -> Void)?

    /// ☰ touché sur un écran Gluciprote : Loop présente le menu (`menuView`) par-dessus sa barre.
    public var onMenuRequest: (() -> Void)?

    /// Un écran Gluciprote ouvre un écran du menu (Préparer) : Loop le présente (`menuScreenView`).
    public var onMenuScreenRequest: ((MenuScreen) -> Void)? {
        get { navigation.onMenuScreenRequest }
        set { navigation.onMenuScreenRequest = newValue }
    }

    /// Suivi du diabète activé ou coupé (Configuration) : Loop affiche ou masque son onglet (`showsLoop`).
    public var onShowsLoopChange: (() -> Void)?

    /// Suivi du diabète tel qu'enregistré, lu avant que l'app soit créée (lancement de Loop). Aucun fichier (toute
    /// première ouverture) : coupé, l'app s'ouvre comme Gluciprote seule. Fichier illisible : la valeur par défaut.
    public static var savedTracksDiabetes: Bool {
        struct Saved: Decodable { let settings: Settings }
        guard FileManager.default.fileExists(atPath: Store.fileURL.path) else { return false }
        guard let data = try? Data(contentsOf: Store.fileURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return Settings().tracksGlucose }
        return saved.settings.tracksGlucose
    }

    /// Suivi du diabète en ce moment (Configuration). Coupé : l'îlot de Loop part sans glycémie.
    public var tracksDiabetes: Bool { store.settings.tracksGlucose }

    /// Configuration de Loop abandonnée à l'activation du suivi : le suivi est recoupé.
    public func turnOffDiabetesTracking() {
        store.settings.tracksGlucose = false
    }

    /// Onglet Loop et écrans d'insuline affichés : suivi du diabète activé, ou vraie pompe pilotée par Loop
    /// (jamais masquée tant qu'elle délivre). Faux : l'app devient Gluciprote seule.
    public var showsLoop: Bool { store.settings.tracksGlucose || bridge.pilotsRealPump }

    private var timer: Timer?
    private var importingMeals = false
    private var correctingMeals = false
    private var activeObserver: NSObjectProtocol?
    private var deliveryObserver: NSObjectProtocol?
    /// Dernier état de l'îlot annoncé à Loop (`observeIsland`).
    var islandSignature: IslandLoop.Signature?

    public init(bridge: GlucoprotLoopBridge) {
        self.bridge = bridge
        if firstOpening { store.settings.tracksGlucose = false }
        Glucoprot.shared = self
        MyAirService.shared.store = store
        observeTabRequests()
        // Retour au premier plan : une seule relecture pour tous les onglets.
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.update(rescheduleBasal: true)
                // Alerte du bolus partie Loop fermé : grand message à l'ouverture.
                self?.showPreBolusPromptIfDue()
                // R10 : demande de repas persistée pendant les 12 s, reprise ou refusée après un relancement.
                if let self { EnteredMealDelivery.shared.resumePending(bridge: self.bridge, store: self.store) }
            }
        }
        // Loop reste actif en arrière-plan (pompe, capteur) : la prévision y est vérifiée aussi.
        timer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update(rescheduleBasal: false) }
        }
        if let name = bridge.automaticMealDeliveryDidChange {
            deliveryObserver = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshAutomaticMealDelivery() }
            }
        }
        update(rescheduleBasal: true)
        bridge.onTherapyChange = { [weak self] in
            guard let self else { return }
            self.therapySync.scheduleSync(store: self.store, bridge: self.bridge)
        }
        observeSettings()
        observeDiabetesTracking()
        observeHealthRecords()
        // « Mes îlots » : l'îlot de Loop suit l'îlot choisi ici ou dans Gluciprote seule.
        observeIsland()
    }

    /// Un repas, une basale au stylo ou une pesée enregistré, modifié ou supprimé part aussitôt dans Santé.
    private func observeHealthRecords() {
        withObservationTracking {
            _ = store.meals
            _ = store.penBasals
            _ = store.weights
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // Suivi relancé avant l'écriture : un enregistrement pendant celle-ci n'est pas manqué.
                self.observeHealthRecords()
                await self.health.run(store: self.store, loop: self.bridge)
            }
        }
    }

    /// Suivi du diabète changé (ici ou dans Gluciprote seule) : Loop met sa barre à jour.
    private func observeDiabetesTracking() {
        withObservationTracking {
            _ = store.settings.tracksGlucose
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observeDiabetesTracking()
                self.onShowsLoopChange?()
            }
        }
    }

    /// Un réglage du traitement modifié dans Gluciprote (ici ou dans Gluciprote seule) est aussitôt relu dans Loop :
    /// Loop reste la seule source, rien ne part vers Loop.
    private func observeSettings() {
        withObservationTracking {
            _ = LoopTherapy(settings: store.settings)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.therapySync.scheduleSync(store: self.store, bridge: self.bridge)
                self.observeSettings()
            }
        }
    }

    deinit {
        timer?.invalidate()
        if let deliveryObserver { NotificationCenter.default.removeObserver(deliveryObserver) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    /// Onglet affiché, recopié par Loop. nil : l'onglet Loop.
    public var selectedTab: Screen? {
        get { Screen.allCases.first { $0.tab == navigation.tab } }
        set { navigation.tab = newValue?.tab ?? .loop }
    }

    /// Réglages Glucoprot (présentés en feuille, avec un bouton Fermer).
    public func settingsView() -> AnyView {
        AnyView(ScreenRoot(app: self, tab: nil, content: AnyView(SettingsView()), menuAction: nil))
    }

    public func alertsView(focus: String?) -> AnyView {
        AnyView(NavigationStack {
            AlertMessagesPage(loop: bridge, focus: focus, modal: true)
        }.environment(store).environment(monitor).environment(navigation)
            .environment(libre).environment(\.loopBridge, bridge))
    }

    public func view(_ screen: Screen) -> AnyView {
        let content: AnyView
        switch screen {
        case .meal: content = AnyView(MealView())
        case .dashboard: content = AnyView(DashboardView())
        case .day: content = AnyView(DayView())
        case .trends: content = AnyView(TrendsView())
        case .foods: content = AnyView(FoodsView())
        case .advice: content = AnyView(RecommendationView())
        case .analysis: content = AnyView(AnalysisView())
        case .settings: content = AnyView(SettingsView())
        case .trio: content = AnyView(TrioForecastView())
        }
        return AnyView(ScreenRoot(app: self, tab: screen.tab, content: content,
                                  menuAction: .open { [weak self] in self?.onMenuRequest?() }))
    }

    /// Menu ☰ de Loop (thèmes, écrans Gluciprote et écrans de Loop), présenté en plein écran sur fond transparent.
    public func menuView(onSelect: @escaping (MenuScreen) -> Void, onClose: @escaping () -> Void) -> AnyView {
        AnyView(SideMenu(sections: AppNavigation.menuSections(inLoop: true, showsLoop: showsLoop), onSelect: onSelect, onClose: onClose,
                         alerts: bridge)
            .environment(store).environment(monitor).environment(navigation).environment(libre)
            .environment(\.loopBridge, bridge)
            .fontDesign(.rounded)
            .tint(Theme.accent))
    }

    /// Écran Gluciprote ouvert depuis le menu, avec une flèche de retour (`onBack`) ; nil pour Log et Fantôme,
    /// que Loop affiche lui-même.
    public func menuScreenView(_ screen: MenuScreen, onBack: @escaping () -> Void) -> AnyView? {
        guard let tab = screen.tab else { return nil }
        return AnyView(ScreenRoot(app: self, tab: tab, content: AnyView(MenuScreenView(screen: screen)),
                                  menuAction: .back(onBack), menuScreen: screen))
    }

    /// Relit les glycémies (capteur de Loop, puis LibreLinkUp s'il est configuré) et vérifie la prévision.
    private func update(rescheduleBasal: Bool) {
        // Signe de vie : tant qu'il est récent, Gluciprote seule laisse l'écriture dans Santé à Loop.
        HealthSync.recordInLoopHeartbeat()
        // Gluciprote a pu modifier les données partagées pendant notre absence.
        store.reloadIfChanged()
        ClaudeHistory.shared.reloadIfChanged()
        // Seul Gluciprote dans Loop notifie : il reprend les repas supprimés, les rappels alcool et pesée de l'app seule
        // (aussi au lancement, où la lecture des repas ne déclenche rien).
        UnmatchedInsulin.schedule(LoopMealLog.deletedMealsByID, meals: store.meals,
                                  insulinDuration: store.settings.longestInsulinActiveDuration)
        AlcoholReminder.reschedule(meals: store.meals)
        WeightReminder.reschedule(entries: store.weights)
        MonthlyReview.reschedule(enabled: store.settings.monthlyReview)
        Task {
            if rescheduleBasal {
                // Rappels des basales programmées pour les deux semaines à venir.
                await BasalReminders.schedule(store.settings.basalPrograms)
                // Rappels des rendez-vous et des prises de sang (une semaine avant, la veille) : reposés au
                // lancement, pour qu'une mise à jour de l'app les programme sans attendre une saisie.
                await CareAgendaStore.scheduleReminders(CareAgendaStore.load())
                // Rappel mensuel d'export vers le Mac (V104).
                ExportReminder.reschedule()
            }
            await therapySync.sync(store: store, bridge: bridge)
            await importMeals()
            await correctMeals()
            await refresh()
            await monitor.check(store: store, libre: libre, syncSensor: false)
            // Loop v4, tant que l'utilisateur fait ses bolus : alerte « c'est l'heure du bolus » avant les repas habituels.
            await checkPreBolus()
            // Filet de sécurité : alerte à l'heure du repas, délivrée par l'iPhone même si Loop dort.
            await refreshMealNotifications()
            // Montre ancienne : glycémie et insuline active de Loop, toutes les 5 min tant que Loop tourne.
            await WatchCalendar.shared.refresh(store: store, loop: bridge)
            // Journal des prévisions : résultats des nouvelles mesures ; au retour au premier plan, jours sportifs
            // d'après Santé (même réglage « Lire l'activité » que Journée).
            store.completeForecasts()
            if rescheduleBasal { await store.tagSportDays(HealthActivity()) }
            // Mesures de la montre dans Santé (cœur, sommeil, oxygène…), relues au retour au premier plan.
            if rescheduleBasal { await HealthVitals.shared.refresh(settings: store.settings) }
            // Rattrapage : ce qui n'a pas pu partir dans Santé, les nouvelles glycémies et doses de la pompe.
            await health.run(store: store, loop: bridge)
        }
    }

    /// Repas des 8 dernières heures saisis dans Gluciprote seule : Loop ne les connaît pas, son insuline
    /// active et ses glucides actifs seraient faux. Chaque repas n'est repris qu'une fois ; une
    /// modification faite ensuite dans Journée part par `correctMeals`.
    private func importMeals() async {
        // Une seule reprise à la fois : deux en parallèle ajouteraient deux fois la même insuline.
        guard !importingMeals else { return }
        importingMeals = true
        defer { importingMeals = false }
        await LoopMealImport.run(meals: store.meals, now: .now, bridge: bridge)
    }

    /// Lance la reprise des repas tout de suite (même garde `importingMeals` que le passage périodique).
    func importMealsNow() async {
        await importMeals()
    }

    /// Repas corrigés ou supprimés dans Gluciprote après leur envoi : la correction part dans Loop.
    private func correctMeals() async {
        // Une seule à la fois : deux passages en parallèle feraient deux fois la même opération.
        guard !correctingMeals else { return }
        correctingMeals = true
        defer { correctingMeals = false }
        await LoopMealSync.run(meals: store.meals, deletedMeals: LoopMealLog.deletedMeals,
                               notInjected: LoopMealLog.notInjectedMeals, loop: bridge,
                               maxDose: LoopMealSync.maxDose(loop: bridge.therapy().maxBolus))
    }

    private func refreshAutomaticMealDelivery() {
        store.attachEnteredMealDeliveries(bridge: bridge)
        // Point 65 : dose en attente d'un bolus, devenue prête (ou abandonnée) côté Loop.
        EnteredMealDelivery.shared.checkHeldMeal(bridge: bridge, store: store)
        guard let delivery = bridge.automaticMealDelivery else { return }
        store.attachAutomaticMealDelivery(episodeID: delivery.episodeID, carbEntryIDs: delivery.carbEntryIDs,
                                          deliveredUnits: delivery.deliveredUnits)
    }

    func refresh() async {
        refreshAutomaticMealDelivery()
        let since = Calendar.current.date(byAdding: .day, value: -2, to: .now) ?? .now
        let samples = await bridge.glucoseSamples(since: since)
        store.mergeSensorReadings(samples.map { GlucoseReading(date: $0.date, mgdl: $0.mgdl, source: .loop) })
        // Doses des dernières 24 h vues par Loop, selon le mode (pilotage : tout ; PDM : bolus déclarés) : toutes les
        // prévisions et alertes de Gluciprote les comptent.
        let dayAgo = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
        store.detectedMeals = bridge.mealDetections(since: Date.now.addingTimeInterval(-8 * 86400))
        store.loopBoluses = CorrectionBoluses.countedLoopDoses(await bridge.insulinDeliveries(start: dayAgo, end: .now),
                                                               pilotsRealPump: bridge.pilotsRealPump)
        await libre.sync(into: store)
        await MyAirService.shared.sync(into: store)
    }

    /// Suit `navigation.tab`, que les écrans changent pour passer d'un onglet à l'autre.
    private func observeTabRequests() {
        withObservationTracking {
            // Le compteur, pas l'onglet : redemander l'onglet affiché doit aussi fermer l'écran du menu.
            _ = navigation.tabRequests
        } onChange: { [weak self] in
            // onChange part avant la modification : l'onglet est lu au tour suivant.
            Task { @MainActor in
                guard let self else { return }
                self.onTabRequest?(self.selectedTab)
                self.observeTabRequests()
            }
        }
    }
}

private struct ScreenRoot: View {
    let app: Glucoprot
    /// Onglet de cet écran ; nil pour les réglages ouverts depuis Loop.
    let tab: AppNavigation.Tab?
    let content: AnyView
    /// ☰ (écran de la barre), flèche de retour (écran du menu) ou rien (feuille).
    let menuAction: MenuAction?
    /// Écran ouvert depuis le menu ☰, présenté par-dessus la barre : c'est lui qui ouvre le détail des alertes
    /// tant qu'il est affiché (l'onglet du dessous ne peut plus rien présenter).
    var menuScreen: MenuScreen? = nil

    var body: some View {
        content
            .environment(app.store)
            .environment(app.libre)
            .environment(app.navigation)
            .environment(app.monitor)
            .environment(\.loopBridge, app.bridge)
            .environment(app.therapySync)
            .environment(app.health)
            .environment(\.menuAction, menuAction)
            .safeAreaInset(edge: .top, spacing: 0) {
                if tab != nil {
                    LoopTherapyBanner(sync: app.therapySync)
                        .environment(app.store)
                        .environment(app.therapySync)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { EnteredMealBanner() }
            .fontDesign(.rounded)
            .tint(Theme.accent)
            .overlay(alignment: .top) {
                if let tab, tab != .meal {
                    AlertBanner()
                        .environment(app.monitor)
                        .animation(.spring, value: app.monitor.active)
                }
            }
            .sensoryFeedback(.warning, trigger: app.monitor.alertCount) { _, _ in showsAlerts }
            .onAppear { if let menuScreen { app.navigation.menuScreen = menuScreen } }
            .onDisappear { if menuScreen != nil, app.navigation.menuScreen == menuScreen { app.navigation.menuScreen = nil } }
            // Chaque onglet a son écran : seul celui affiché ouvre le détail de l'alerte.
            .sheet(item: presentedAlert) { alert in
                AlertDetailView(alert: alert)
                    .environment(app.store)
                    .environment(app.navigation)
                    .environment(app.libre)
                    .environment(app.monitor)
                    .environment(\.loopBridge, app.bridge)
                    .fontDesign(.rounded)
                    .tint(Theme.accent)
            }
    }

    /// Écran du menu affiché : lui seul ; sinon l'onglet affiché.
    private var showsAlerts: Bool {
        if menuScreen != nil { return app.navigation.menuScreen == menuScreen }
        return tab != nil && tab == app.navigation.tab && app.navigation.menuScreen == nil
    }

    private var presentedAlert: Binding<ForecastAlert?> {
        Binding(
            get: { showsAlerts ? app.monitor.presented : nil },
            set: { app.monitor.presented = $0 }
        )
    }
}

/// Repas déjà dans Loop, enregistrés depuis Loop ou repris de Gluciprote seule.
enum LoopMealLog {
    private static let key = "glucoprot.meals.inLoop"

    private static var ids: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: key) }
    }

    static func contains(_ id: UUID) -> Bool { ids.contains(id.uuidString) }
    /// Le repas est entièrement dans Loop : pas de bolus à noter, ou dose notée. La reprise
    /// (`importMeals`) n'envoie que les glucides, jamais de dose : seule la pompe injecte, son journal fait foi.
    /// `injectedByPump` : dose envoyée à la pompe par l'écran Bolus de Loop, déjà dans son journal (06/12/2026 : sans
    /// ce cas, le repas était repris et une dose DÉCLARÉE s'ajoutait à la dose INJECTÉE).
    static func isLogged(bolus: Double, manualDose: String?, injectedByPump: Bool = false) -> Bool {
        bolus <= 0 || manualDose != nil || injectedByPump
    }
    static func insert(_ id: UUID) { ids.insert(id.uuidString) }
    static func remove(_ id: UUID) { ids.remove(id.uuidString) }
    /// Seuls les repas récents servent : la liste ne grossit pas.
    static func keep(_ recent: [UUID]) { ids = ids.intersection(recent.map(\.uuidString)) }

    // MARK: Lien repas → entrées de glucides de Loop

    /// Entrées de glucides (et dose au stylo) de Loop créées pour chaque repas : elles ne partent jamais dans
    /// Santé à part, et une correction du repas y est reportée (`LoopMealSync`). Partagé par les deux apps (App Group).
    struct Links: Codable, Equatable {
        /// Plus long que les 7 jours de glucides gardés par Loop.
        static let retention: TimeInterval = 8 * 86_400

        var byMeal: [UUID: LoopMealLink] = [:]

        init(byMeal: [UUID: LoopMealLink] = [:]) {
            self.byMeal = byMeal
        }

        private enum CodingKeys: String, CodingKey { case byMeal }

        /// Lu entrée par entrée : une entrée illisible est sautée, les autres liens restent.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Dictionnaire à clés UUID : tableau clé, valeur, clé, valeur…
            guard var pairs = try? container.nestedUnkeyedContainer(forKey: .byMeal) else { return }
            while !pairs.isAtEnd {
                let key = try pairs.decode(Lenient<UUID>.self).value
                guard !pairs.isAtEnd else { break }
                let link = try pairs.decode(Lenient<LoopMealLink>.self).value
                if let key, let link { byMeal[key] = link }
            }
        }

        var carbEntries: Set<UUID> { Set(byMeal.values.flatMap(\.carbSyncIDs).compactMap(UUID.init(uuidString:))) }

        /// Un repas supprimé garde son lien : sa suppression part dans Loop, et ses glucides, s'ils y restent,
        /// ne partent pas dans Santé.
        mutating func prune(now: Date) {
            byMeal = byMeal.filter { now.timeIntervalSince($0.value.sentDate) <= Self.retention }
        }
    }

    private static let linksKey = StorageKeys.loopCarbLinks
    private static let suiteName = AppGroup.identifier

    static var links: Links {
        get {
            guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: linksKey),
                  let links = try? JSONDecoder().decode(Links.self, from: data) else { return Links() }
            return links
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults(suiteName: suiteName)?.set(data, forKey: linksKey)
        }
    }

    static func link(meal: UUID, _ link: LoopMealLink, now: Date = .now) {
        var current = links
        current.byMeal[meal] = link
        current.prune(now: now)
        links = current
    }

    // MARK: Repas supprimés dans Gluciprote

    /// Repas supprimés par la personne (Journée, éditeur), avec la date de suppression : seuls ceux-là
    /// sont supprimés de Loop. Un repas seulement absent du journal ne l'est jamais.
    private static let deletedKey = "glucoprot.meals.deletedForLoop"

    /// Aussi lus par l'alerte « Insuline sans repas » (`UnmatchedInsulin`).
    static var deletedMealsByID: [UUID: DeletedMeal] {
        get {
            guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: deletedKey),
                  let deleted = try? JSONDecoder().decode([UUID: DeletedMeal].self, from: data) else { return [:] }
            return deleted
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults(suiteName: suiteName)?.set(data, forKey: deletedKey)
        }
    }

    static var deletedMeals: Set<UUID> { Set(deletedMealsByID.keys) }

    /// Repas supprimés dont le bolus n'a pas été injecté : leur dose notée à la main est retirée de Loop.
    static var notInjectedMeals: Set<UUID> { Set(deletedMealsByID.filter { $0.value.notInjected == true }.keys) }

    /// Gardés aussi longtemps que les liens (8 jours). Programme l'alerte « Insuline sans repas »
    /// des repas avec bolus ; `remaining` : le journal après suppression. `injected` à faux : la personne
    /// a dit que le bolus n'a pas été injecté ; il n'est plus compté (insuline active, alerte, Loop).
    static func markDeleted(_ meals: [Meal], remaining: [Meal], insulinDuration: TimeInterval, injected: Bool = true,
                            now: Date = .now) {
        var current = deletedMealsByID.filter { now.timeIntervalSince($0.value.deletedAt) <= Links.retention }
        var added: [UUID: DeletedMeal] = [:]
        for meal in meals {
            added[meal.id] = DeletedMeal(deletedAt: now, mealDate: meal.date, bolus: injected ? meal.bolus : 0, carbs: meal.carbs,
                                         notInjected: injected || meal.bolus <= 0 ? nil : true)
        }
        current.merge(added) { _, new in new }
        deletedMealsByID = current
        UnmatchedInsulin.schedule(added, meals: remaining, insulinDuration: insulinDuration, now: now)
    }
}

// Réponses par défaut (ponts sans repas automatique) : proposition ordinaire.
public extension GlucoprotLoopBridge {
    func deviceSnapshot(now: Date) -> LoopDeviceSnapshot? { nil }
    func coverageInfo(_ request: CoverageRequest) async -> CoverageInfo? { nil }
    func presentAnnouncedMeal() {}
    func habitualMealCard() -> HabitualMealCardInfo? { nil }
    func rescaleHabitualMeal(more: Bool, completion: @escaping (String?) -> Void) { completion("Indisponible.") }
    func validateHabitualMeal() {}

    func mealDetections(since: Date) -> [DetectedMealInfo] { [] }

    var automaticMealDosing: Bool { false }

    var recentAutomaticMealUnits: Double? { nil }

    func presentAutoMealRemainder() {}

    func suspendBasalForExcess(units: Double) async -> String { "Pas de pompe pilotée par Loop : rien n'a été coupé." }

    var alertsMuteStatus: String? { nil }
    var alertsMuteChoices: [(id: String, label: String)] { [] }
    func muteAlerts(choice: String) {}
    func unmuteAlerts() {}

    var hypoGuardRules: [HypoGuardRuleLine] { [] }
    func hypoGuardSettingsView() -> AnyView? { nil }
    func splitBolusSettingsView() -> AnyView? { nil }
    func liveActivitySettingsView() -> AnyView? { nil }
    func pumpReviewSection(focus: String?) -> AnyView? { nil }
    var pendingPumpReviews: Int { 0 }
    var awaitingPumpReviewIDs: Set<String>? { nil }
}

/// Point 65 : où en est une dose de repas mise en attente par Loop. `ready` : dose recalculée à confirmer après 12 s ;
/// `admitted` : la confirmation a été acceptée ; `gone` : plus d'attente (abandonnée, expirée ou inconnue) ;
/// `abandoned` : dose en attente de données fraîches abandonnée, avec le motif réel de Loop.
public enum HeldEnteredMeal: Equatable, Sendable {
    case waiting, ready(units: Double), admitted, gone
    case abandoned(reason: String)
}

public extension GlucoprotLoopBridge {
    var enteredMealClosedLoop: Bool { false }
    var enteredMealActiveEpisode: Bool { false }
    func reopenAnnouncedMealForEntry() -> Bool { false }
    var automaticMealDelivery: (episodeID: UUID, carbEntryIDs: [UUID], deliveredUnits: Double?)? { nil }
    var automaticMealDeliveryDidChange: Notification.Name? { nil }
    func enteredMealCountdown(began: Bool) {}
    // V104 : par défaut, duo et carré refusent toujours.
    func splitMealCheck(choice: MealSplitChoice, units: Double, carbs: Double, durationMinutes: Int,
                        since: Date?) async -> SplitMealCheck {
        SplitMealCheck(refusal: "Bolus duo et carré indisponibles.")
    }
    func authenticateSplitMeal(_ reason: String) async -> String? { "Identification indisponible : rien n'est parti." }
    func startSplitMeal(choice: MealSplitChoice, units: Double, durationMinutes: Int, requestID: UUID,
                        since: Date, generation: Int) async -> String? {
        "Bolus duo et carré indisponibles."
    }
    func presentSecondMealBolus(carbs: Double, bolus: Double, date: Date, foodType: String,
                                completion: @escaping @MainActor (Double?, UUID?) -> Void) {
        presentBolus(carbs: carbs, bolus: bolus, date: date, foodType: foodType, detail: nil, completion: completion)
    }
    var automaticMealSurplus: Double? { nil }
    func enteredMealDelivered(requestID: UUID) -> Double? { nil }
    func sendEnteredMeal(units: Double, carbs: Double, mealDate: Date, requestID: UUID, unitsIndicated: Bool,
                         completion: @escaping @MainActor (Bool, String) -> Void) {
        completion(false, "Envoi du repas indisponible")
    }
    func mealCoveredBySplitBolus(carbs: Double, mealID: UUID) -> String? { nil }
    func heldEnteredMeal(requestID: UUID) -> HeldEnteredMeal { .gone }
    func cancelHeldEnteredMeal(requestID: UUID) {}
    func enteredMealCarbsWritten(requestID: UUID) {}
    func incorporateEnteredMeal(totalUnits: Double, mealDate: Date, carbEntryID: UUID,
                                completion: @escaping @MainActor (Bool) -> Void) { completion(false) }
    func saveEnteredAutomaticMealCarbs(_ carbs: Double, date: Date, foodType: String) async
        -> (saved: Bool, carbEntryID: UUID?) { (false, nil) }
    var replaceableEstimatedCarbID: UUID? { nil }
    var enteredRemainderPlan: Double? { nil }
    var enteredRemainderStatus: (text: String, settled: Bool)? { nil }
    func replaceEstimatedMealCarbs(_ carbs: Double, date: Date, foodType: String) async
        -> (saved: Bool, carbEntryID: UUID?) { (false, nil) }
    func appEstimatedCarbEntries(since start: Date) async -> [LoopCarbEntry]? { [] }
    func removeAppEstimate(_ id: UUID) async -> Bool { false }
    func writeReplacementCarbs(_ carbs: Double, date: Date, foodType: String) async
        -> (saved: Bool, carbEntryID: UUID?) { (false, nil) }
}

// Réponse par défaut : le simulateur garde les réglages de Gluciprote.
public extension GlucoprotLoopBridge {
    func hourTherapy(at date: Date) -> LoopHourTherapy? { nil }
}

/// Réglages de Loop d'une heure donnée, en mg/dL.
public struct LoopHourTherapy: Equatable, Sendable {
    public var sensitivity: Double?
    public var target: Double?
    public init(sensitivity: Double? = nil, target: Double? = nil) {
        self.sensitivity = sensitivity
        self.target = target
    }
}

// Réponse par défaut : Loop ne fournit rien pour le rapport.
public extension GlucoprotLoopBridge {
    func careReportLoopData(from: Date, to: Date, detailedDays: Set<Date>) async -> CareReportLoopData? { nil }
}

// MARK: Rapport pour l'équipe médicale : types de transport (copies simples de ceux de LoopV4Kit, sans l'importer)

/// D'où vient un bolus (copie de `BolusOrigin` de Loop).
public enum CareBolusOrigin: String, Codable, CaseIterable, Sendable {
    case user, loopCorrection, autoMeal, announcedMeal
    /// Fait au PDM ou au stylo, déclaré dans Loop.
    case declared

    public func label(firstName: String) -> String {
        switch self {
        case .user: firstName
        case .loopCorrection: "Correction de Loop"
        case .autoMeal: "Repas automatique"
        case .announcedMeal: "Je mange"
        case .declared: "PDM ou stylo"
        }
    }
}

/// Type d'un repas annoncé par « Je mange » (copie de `AnnouncedMealType`).
public enum CareAnnouncedMealType: String, Codable, CaseIterable, Sendable {
    case usual, restaurant, fastFood, snack, apero, gouter

    public var label: String {
        switch self {
        case .usual: "Repas habituel"
        case .restaurant: "Restaurant"
        case .fastFood: "Fast-food"
        case .snack: "Grignotage"
        case .apero: "Apéro (avec alcool)"
        case .gouter: "Goûter (sans alcool)"
        }
    }
}

/// Totaux d'un jour lus dans la pompe (copie de `PumpDayTotals`).
public struct CarePumpDayTotals: Equatable, Sendable {
    public var day: Date
    public var bolus: Double
    public var basal: Double
    public var total: Double
    /// Total rapporté par la pompe elle-même, quand l'enregistrement a été lu.
    public var pumpTotal: Double?
    /// Journée entièrement lue.
    public var complete: Bool
    public init(day: Date, bolus: Double, basal: Double, total: Double, pumpTotal: Double? = nil, complete: Bool = false) {
        self.day = day; self.bolus = bolus; self.basal = basal; self.total = total
        self.pumpTotal = pumpTotal; self.complete = complete
    }
}

/// Chiffres d'un jour côté Loop (copie de `CareReportDayFigures`).
public struct CareReportLoopDay: Equatable, Sendable {
    public var day: Date
    public var bolusByOrigin: [CareBolusOrigin: Double]
    public var basalDelivered: Double
    public var basalScheduled: Double
    public var cuts: Int
    public var cutMinutes: Double
    public var pump: CarePumpDayTotals?
    public var discrepancies: Int
    public var corrections: Int
    public var announcedByType: [CareAnnouncedMealType: Int]
    public var aperos: Int
    /// Repas détectés par Loop ce jour-là, et parmi eux ceux sans saisie (même règle que le débrief).
    public var detectedMeals: Int
    public var unloggedMeals: Int
    /// Écart du réservoir du jour, en clair (`DayReport.reservoirLine` de Loop) ; nil : rien à signaler ou pas lu.
    public var reservoirLine: String?

    public init(day: Date, bolusByOrigin: [CareBolusOrigin: Double] = [:], basalDelivered: Double = 0, basalScheduled: Double = 0,
                cuts: Int = 0, cutMinutes: Double = 0, pump: CarePumpDayTotals? = nil, discrepancies: Int = 0,
                corrections: Int = 0, announcedByType: [CareAnnouncedMealType: Int] = [:], aperos: Int = 0,
                detectedMeals: Int = 0, unloggedMeals: Int = 0, reservoirLine: String? = nil) {
        self.day = day; self.bolusByOrigin = bolusByOrigin; self.basalDelivered = basalDelivered
        self.basalScheduled = basalScheduled; self.cuts = cuts; self.cutMinutes = cutMinutes; self.pump = pump
        self.discrepancies = discrepancies; self.corrections = corrections; self.announcedByType = announcedByType
        self.aperos = aperos; self.detectedMeals = detectedMeals; self.unloggedMeals = unloggedMeals
        self.reservoirLine = reservoirLine
    }

    /// Bolus total du jour, toutes origines.
    public var bolusTotal: Double { bolusByOrigin.values.reduce(0, +) }
}

/// Basale programmée (U/h) sur un intervalle (copie de `BasalStep`).
public struct CareBasalStep: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var rate: Double
    public init(start: Date, end: Date, rate: Double) { self.start = start; self.end = end; self.rate = rate }
}

/// Basale délivrée (U/h) sur un intervalle (copie de `DeliveredBasalStep`).
public struct CareDeliveredBasalStep: Equatable, Sendable {
    public enum Kind: Sendable { case scheduled, temp, cut, suspended }
    public var start: Date
    public var end: Date
    public var rate: Double
    public var kind: Kind
    public var pumpConfirmed: Bool
    public init(start: Date, end: Date, rate: Double, kind: Kind, pumpConfirmed: Bool = false) {
        self.start = start; self.end = end; self.rate = rate; self.kind = kind; self.pumpConfirmed = pumpConfirmed
    }
}

/// Un bolus d'une journée détaillée (copie de `DayBolus`).
public struct CareDayBolus: Equatable, Sendable {
    public enum Mark: Sendable { case confirmed, discrepancy }
    public var date: Date
    public var units: Double
    public var origin: CareBolusOrigin
    /// nil : pompe pas lue sur ce moment, ou dose saisie à la main.
    public var mark: Mark?
    public init(date: Date, units: Double, origin: CareBolusOrigin, mark: Mark? = nil) {
        self.date = date; self.units = units; self.origin = origin; self.mark = mark
    }
}

/// Une journée détaillée (copie de `CareDayData`) : de quoi dessiner les panneaux basale, bolus, glucides, pilotage.
public struct CareReportLoopDayDetail: Equatable, Sendable {
    public var day: Date
    public var scheduledBasal: [CareBasalStep]
    public var deliveredBasal: [CareDeliveredBasalStep]
    public var boluses: [CareDayBolus]
    public var announcedCarbs: [(Date, CareAnnouncedMealType)]
    public var detectedCarbs: [(Date, Double)]
    /// « Fermée · Gluciprote », « PDM »...
    public var pilotBands: [(start: Date, end: Date, label: String)]
    /// 0 h à 6 h.
    public var night: DateInterval

    public init(day: Date, scheduledBasal: [CareBasalStep] = [], deliveredBasal: [CareDeliveredBasalStep] = [],
                boluses: [CareDayBolus] = [], announcedCarbs: [(Date, CareAnnouncedMealType)] = [],
                detectedCarbs: [(Date, Double)] = [], pilotBands: [(start: Date, end: Date, label: String)] = [],
                night: DateInterval) {
        self.day = day; self.scheduledBasal = scheduledBasal; self.deliveredBasal = deliveredBasal
        self.boluses = boluses; self.announcedCarbs = announcedCarbs; self.detectedCarbs = detectedCarbs
        self.pilotBands = pilotBands; self.night = night
    }

    public static func == (a: CareReportLoopDayDetail, b: CareReportLoopDayDetail) -> Bool {
        a.day == b.day && a.scheduledBasal == b.scheduledBasal && a.deliveredBasal == b.deliveredBasal
            && a.boluses == b.boluses && a.night == b.night
            && a.announcedCarbs.map(\.0) == b.announcedCarbs.map(\.0) && a.announcedCarbs.map(\.1) == b.announcedCarbs.map(\.1)
            && a.detectedCarbs.map(\.0) == b.detectedCarbs.map(\.0) && a.detectedCarbs.map(\.1) == b.detectedCarbs.map(\.1)
            && a.pilotBands.map({ [$0.start, $0.end] }) == b.pilotBands.map({ [$0.start, $0.end] })
            && a.pilotBands.map(\.label) == b.pilotBands.map(\.label)
    }
}

/// Tout ce que Loop fournit au rapport pour l'équipe médicale (copie simple de `CareReportFigures` et des données
/// de Loop, sans importer LoopV4Kit). Rempli côté Loop par la tâche 30 ; nil quand Loop ne fournit rien.
public struct CareReportLoopData {
    public var days: [CareReportLoopDay]
    /// Coupures et suspensions : début, fin (nil : en cours), raison.
    public var cuts: [(start: Date, end: Date?, reason: String)]
    public var discrepancyLines: [String]
    public var patchChanges: [Date]
    public var sensorChanges: [Date]
    /// Raisons de fin de basale lisibles (occlusion, réservoir vide, maximum horaire...).
    public var pumpAlarmLines: [String]
    /// Réglages en vigueur (pont `therapy()`).
    public var settingsNow: LoopTherapy
    public var settingsChanges: [(date: Date, text: String)]
    public var pilotPeriods: [PilotPeriod]
    public var aperos: [Date]
    public var alertLines: [String]
    /// Périodes sans capteur, sans boucle ou sans lecture de la pompe, avec leur nature.
    public var gaps: [(DateInterval, String)]
    public var limits: [String]
    public var dayDetails: [CareReportLoopDayDetail]

    public init(days: [CareReportLoopDay] = [], cuts: [(start: Date, end: Date?, reason: String)] = [],
                discrepancyLines: [String] = [], patchChanges: [Date] = [], sensorChanges: [Date] = [],
                pumpAlarmLines: [String] = [], settingsNow: LoopTherapy = LoopTherapy(),
                settingsChanges: [(date: Date, text: String)] = [], pilotPeriods: [PilotPeriod] = [],
                aperos: [Date] = [], alertLines: [String] = [], gaps: [(DateInterval, String)] = [],
                limits: [String] = [], dayDetails: [CareReportLoopDayDetail] = []) {
        self.days = days; self.cuts = cuts; self.discrepancyLines = discrepancyLines; self.patchChanges = patchChanges
        self.sensorChanges = sensorChanges; self.pumpAlarmLines = pumpAlarmLines; self.settingsNow = settingsNow
        self.settingsChanges = settingsChanges; self.pilotPeriods = pilotPeriods; self.aperos = aperos
        self.alertLines = alertLines; self.gaps = gaps; self.limits = limits; self.dayDetails = dayDetails
    }
}

public extension GlucoprotLoopBridge {
    @MainActor func splitBolusCard(now: Date) -> AnyView? { nil }
    @MainActor func reducedDoseCard(now: Date) -> AnyView? { nil }
}
