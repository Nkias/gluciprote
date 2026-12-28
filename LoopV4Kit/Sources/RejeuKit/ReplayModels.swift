// RejeuKit : types du rejeu fidèle (lots A et B de la V106). Outil du Mac seulement : rien ici ne tourne dans
// l'application, rien ne parle à une pompe.
import Foundation
import LoopV4Kit

/// Dose que le rejeu aurait envoyée seul (correction automatique ou part de repas automatique).
public struct ReplayDose: Equatable, Sendable {
    public enum Kind: String, Sendable { case correction, mealPart }
    public var date: Date
    public var units: Double
    public var kind: Kind
    public init(date: Date, units: Double, kind: Kind) {
        self.date = date; self.units = units; self.kind = kind
    }
}

/// Ce qu'une boucle rejouée a fait, et pourquoi (compté dans le rapport d'écarts).
public enum ReplayReason: String, Sendable, CaseIterable {
    /// L'algorithme sur mesure ne pilote pas la pompe à cette boucle (boucle ouverte ou pompe simulée).
    case notPiloted
    /// Épisode de repas automatique en cours : aucune correction (`mealActive` de `consider`).
    case mealEpisodeActive, mealWaiting, mealStarted, mealRefused, mealPartRefused
    /// Silence après un envoi ou un geste de l'utilisateur (`isQuiet`).
    case quiet
    case noProposal, suggest, withheld, refusedLocks, refusedCeiling, refusedPreSend, sent
}

/// Variante de règle mesurée (pistes P1 à P3). `reference` : les règles de l'application, sans changement.
public struct ReplayVariant: Equatable, Sendable {
    /// Piste 1 : seconde réduction de `ClosedCorrectionPolicy.automaticUnits` hors repas.
    public enum OutsideMeal: Equatable, Sendable {
        /// L'application : 40 % de la correction, 2 U au plus.
        case current
        /// Une seule réduction : la correction de `CorrectionPolicy` part entière (5 U au plus, plancher 110 gardé).
        case single
        /// Variante intermédiaire : `fraction` de la correction, `maximum` U au plus (60 % et 3 U dans la mission).
        case intermediate(fraction: Double, maximum: Double)
    }

    public var name: String
    public var outsideMeal: OutsideMeal
    /// Piste 2 : le verrou V4 (8 U fixes) devient un plafond calculé, max(8, (glycémie − 110) ÷ sensibilité).
    public var computedInsulinOnBoardCeiling: Bool
    /// Piste 3 : un épisode de repas peut s'ouvrir et envoyer ses parts sous V4 (tous les autres plafonds restent).
    public var openMealUnderV4: Bool

    public init(name: String, outsideMeal: OutsideMeal = .current, computedInsulinOnBoardCeiling: Bool = false,
                openMealUnderV4: Bool = false) {
        self.name = name
        self.outsideMeal = outsideMeal
        self.computedInsulinOnBoardCeiling = computedInsulinOnBoardCeiling
        self.openMealUnderV4 = openMealUnderV4
    }

    public static let reference = ReplayVariant(name: "référence")
    public static let p1Single = ReplayVariant(name: "P1 une seule réduction", outsideMeal: .single)
    public static let p1Intermediate = ReplayVariant(name: "P1 intermédiaire (60 %, 3 U)",
                                                     outsideMeal: .intermediate(fraction: 0.6, maximum: 3))
    public static let p2 = ReplayVariant(name: "P2 plafond d'insuline active calculé", computedInsulinOnBoardCeiling: true)
    public static let p3 = ReplayVariant(name: "P3 épisode de repas ouvert sous V4", openMealUnderV4: true)

    public var isReference: Bool {
        outsideMeal == .current && !computedInsulinOnBoardCeiling && !openMealUnderV4
    }

    /// Plafond d'insuline active de la piste 2 (exemple de la mission) : le plus grand de 8 U et de ce qui ramènerait
    /// la glycémie à 110 mg/dL. Glycémie ou sensibilité illisible : les 8 U de l'application.
    public static func computedCeiling(glucose: Double?, sensitivity: Double) -> Double {
        guard let glucose, glucose.isFinite, sensitivity.isFinite, sensitivity > 0 else { return SafetyLocks.highIOBLimit }
        return max(SafetyLocks.highIOBLimit, (glucose - ClosedCorrectionPolicy.floor) / sensitivity)
    }
}

/// Geste de l'utilisateur, lu dans les journaux (jamais calculable depuis les entrées des boucles).
public enum ReplayEvent: Equatable, Sendable {
    /// « Je mange » : un épisode de repas annoncé démarre (`startAnnouncedMeal`), la suite part à la montée.
    case announcedMeal(AnnouncedStart)
    /// « Je ne mange pas / plus tard » : l'épisode en cours s'arrête.
    case userStopped(date: Date)
    /// Dose décidée par l'utilisateur et envoyée par Loop (repas saisi, reste d'un repas) : silence de 30 min
    /// (`quietAfterRefusal`) ; `inEpisode` : comptée dans l'épisode en cours (`sentUnits`).
    case userDose(date: Date, units: Double, inEpisode: Bool)
    /// Proposition refusée, expirée ou validée à la main : silence de 30 min.
    case closedProposal(date: Date)
    /// Insuline réservée, pas encore envoyée (reste d'un repas admis, bolus duo ou carré) : ajoutée à l'insuline active.
    case reservation(from: Date, to: Date, units: Double)
    /// « Apéro ou goûter ? » posé par l'application (boucle ouverte ou semi-fermée) : `snackAskedAt`, qui retient
    /// pendant 90 min une nouvelle question ou un départ de repas prudent.
    case snackAsked(date: Date)

    public struct AnnouncedStart: Equatable, Sendable {
        public var date: Date
        public var type: AnnouncedMealType?
        /// Total de l'épisode (dose estimée), en U.
        public var estimatedUnits: Double
        public var baselineGlucose: Double?
        /// Première dose, faite par l'utilisateur à l'écran Bolus.
        public var sentFirst: Double
        /// Déjà envoyé par le repas automatique repris.
        public var alreadySent: Double
        public var window: TimeInterval
        public init(date: Date, type: AnnouncedMealType?, estimatedUnits: Double, baselineGlucose: Double?,
                    sentFirst: Double, alreadySent: Double = 0, window: TimeInterval = AutoMealDosing.window) {
            self.date = date; self.type = type; self.estimatedUnits = estimatedUnits
            self.baselineGlucose = baselineGlucose; self.sentFirst = sentFirst; self.alreadySent = alreadySent
            self.window = window
        }
    }

    public var date: Date {
        switch self {
        case .announcedMeal(let start): return start.date
        case .userStopped(let date), .closedProposal(let date), .snackAsked(let date): return date
        case .userDose(let date, _, _): return date
        case .reservation(let from, _, _): return from
        }
    }
}

/// Réglages de l'algorithme adoptés à une date (débrief du soir).
public struct SettingsAdoption: Equatable, Sendable {
    public var date: Date
    public var settings: AlgorithmSettings
    public init(date: Date, settings: AlgorithmSettings) { self.date = date; self.settings = settings }
}

public struct ReplayConfig: Sendable {
    /// Réglages de l'algorithme quand aucune adoption datée ne précède la boucle.
    public var settings: AlgorithmSettings
    /// Adoptions datées : chaque boucle est rejouée avec les réglages en vigueur à sa date, comme l'application
    /// l'a fait. Vide : `settings` partout.
    public var settingsHistory: [SettingsAdoption] = []
    public var variant: ReplayVariant
    /// Gestes de l'utilisateur, appliqués à la première boucle qui les suit.
    public var events: [ReplayEvent]
    /// Dates des annonces « Je mange » enregistrées (première dose connue) : un repas habituel ne démarre pas dans
    /// les 3 h (`AnnouncedMeal.blocksHabitualMeal`), aucune question « Apéro ou goûter ? » dans les 90 min.
    public var announcements: [Date]
    /// Délai entre la boucle et l'envoi réel (relecture juste avant l'envoi) ; 0 : l'envoi part à l'heure de la boucle.
    public var sendDelay: TimeInterval

    public init(settings: AlgorithmSettings = .default, variant: ReplayVariant = .reference, events: [ReplayEvent] = [],
                announcements: [Date] = [], sendDelay: TimeInterval = 0) {
        self.settings = settings; self.variant = variant; self.events = events
        self.announcements = announcements; self.sendDelay = sendDelay
    }
}

/// Une boucle rejouée.
public struct ReplayStep: Sendable {
    public var date: Date
    public var piloted: Bool
    public var reason: ReplayReason
    /// Dose envoyée à cette boucle (une au plus).
    public var dose: ReplayDose?
    public var glucose: Double?
    public var insulinOnBoard: Double
    /// Détail du refus ou de la retenue, en clair (peut citer une glycémie : fichier de mesure seulement).
    public var detail: String?
    /// Cause sans date ni valeur, comptée dans le résumé des écarts.
    public var cause: String?
    /// Épisode de repas en cours après cette boucle, en clair (fichier de mesure seulement).
    public var episodeNote: String?
    /// Ce que le moteur a rendu à cette boucle, en clair (fichier de mesure seulement).
    public var engineNote: String?
    /// Le moteur propose un repas ou signale une montée à cette boucle (pistes 2 et 3 : verrou V4 levé compris).
    public var mealSignal = false
}
