import Foundation

// Détecteurs de repas non annoncés (mission « meal-detect », 05/12/2026). Interface commune pour faire tourner
// plusieurs détecteurs SÉPARÉMENT sur les mêmes entrées : la détection actuelle (référence, `MealPlanner`), le
// détecteur Kalman + CUSUM de base, ses variantes, et plus tard une éventuelle fusion (détecteur à part).
// Aucun détecteur ne lit le résultat d'un autre. Rien ici n'envoie de dose : la décision de dose reste celle de
// `MealPlanner` et passe par tous ses plafonds et verrous.

/// Dose d'insuline vue par un détecteur : bolus (déclaré ou envoyé) ou écart de basale au programme, en U.
public struct InsulinDose: Codable, Equatable, Sendable {
    public var date: Date
    public var units: Double

    public init(date: Date, units: Double) {
        self.date = date
        self.units = units
    }
}

/// Repas saisi, avec les protéines quand elles sont connues (Gluciprote).
public struct EnteredMeal: Codable, Equatable, Sendable {
    public var date: Date
    public var carbs: Double
    public var protein: Double
    public var moment: MealMoment

    public init(date: Date, carbs: Double, protein: Double = 0, moment: MealMoment) {
        self.date = date
        self.carbs = carbs
        self.protein = protein
        self.moment = moment
    }
}

/// Entrées d'un pas de détection (toutes les 5 min). Glycémies en mg/dL, déjà passées (≤ `date`).
public struct MealDetectorInput: Sendable {
    public var date: Date
    public var timeZone: TimeZone
    /// Glycémies des dernières heures (au moins 3 h conseillées), triées ou non.
    public var glucose: [GlucosePoint]
    /// Doses récentes (bolus et écarts de basale) ; une dose notée en retard, avant le pas précédent, n'est pas relue.
    public var insulin: [InsulinDose]
    /// Repas saisis récents (pour les variantes qui s'en servent).
    public var meals: [EnteredMeal]
    public var habits: [MealHabit]
    /// Le contexte du connecteur ne doit pas modifier la référence historique.
    /// Un tableau vide signifie qu’il ne reste aucun horaire, et non un retour à l’historique.
    public internal(set) var daySchedule: [MealHabit]? = nil
    var cusumSchedule: [MealHabit] { daySchedule ?? habits }
    /// Glucides habituels (médiane) par moment, pour la correction de taille.
    public var usualCarbs: [MealMoment: Double]
    public var therapy: TherapyValues
    /// Pic d'action de l'insuline, en minutes (courbe de Loop).
    public var insulinPeakMinutes: Double

    public init(date: Date, timeZone: TimeZone, glucose: [GlucosePoint], insulin: [InsulinDose], meals: [EnteredMeal],
                habits: [MealHabit], usualCarbs: [MealMoment: Double] = [:], therapy: TherapyValues,
                insulinPeakMinutes: Double = 75) {
        self.date = date
        self.timeZone = timeZone
        self.glucose = glucose
        self.insulin = insulin
        self.meals = meals
        self.habits = habits
        self.usualCarbs = usualCarbs
        self.therapy = therapy
        self.insulinPeakMinutes = insulinPeakMinutes
    }

    /// Médiane des glucides saisis par moment.
    public static func medianCarbs(_ meals: [EnteredMeal]) -> [MealMoment: Double] {
        Dictionary(grouping: meals.filter { $0.carbs.isFinite && $0.carbs > 0 }, by: \.moment)
            .mapValues { MealHabits.median($0.map(\.carbs)) }
    }
}

/// Repas détecté par un détecteur.
public struct MealDetection: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var detector: String
    /// Début estimé du repas.
    public var estimatedStart: Date
    /// Moment où la détection a été faite.
    public var detectedAt: Date
    /// Glucides estimés à la détection ; nil si le détecteur n'en donne pas (référence hors habitudes).
    public var carbs: Double?
    /// Glucides réestimés après la détection (correction de taille) ; nil sinon.
    public var revisedCarbs: Double?
    /// Confiance, de 0 à 1.
    public var confidence: Double

    public init(id: UUID = UUID(), detector: String, estimatedStart: Date, detectedAt: Date, carbs: Double?,
                revisedCarbs: Double? = nil, confidence: Double) {
        self.id = id
        self.detector = detector
        self.estimatedStart = estimatedStart
        self.detectedAt = detectedAt
        self.carbs = carbs
        self.revisedCarbs = revisedCarbs
        self.confidence = confidence
    }

    /// Meilleure estimation des glucides : réestimée si elle existe.
    public var bestCarbs: Double? { revisedCarbs ?? carbs }
}

/// Un détecteur : il garde son propre état, sérialisable, et ne voit que ses entrées.
public protocol MealDetector: AnyObject {
    var id: String { get }
    var label: String { get }
    /// Un pas (toutes les 5 min). Renvoie les détections nouvelles ou mises à jour (même `id` : mise à jour).
    func step(_ input: MealDetectorInput) -> [MealDetection]
    func exportState() -> Data?
    func importState(_ data: Data)
}

/// Plusieurs détecteurs, séparés, en parallèle sur les mêmes entrées.
public final class MealDetectorRegistry {
    public private(set) var detectors: [MealDetector]

    public init(detectors: [MealDetector]) {
        self.detectors = detectors
    }

    /// Un pas pour chacun ; les détections sont rangées par détecteur.
    public func step(_ input: MealDetectorInput) -> [String: [MealDetection]] {
        var result: [String: [MealDetection]] = [:]
        for detector in detectors {
            let found = detector.step(input)
            if !found.isEmpty { result[detector.id] = found }
        }
        return result
    }

    public func detector(id: String) -> MealDetector? { detectors.first { $0.id == id } }

    /// Registre de production : référence, CUSUM de base, CUSUM + habitudes (réglages calibrés ou par défaut).
    public static func standard(settings: MealDetectorSettings = .default) -> MealDetectorRegistry {
        MealDetectorRegistry(detectors: [
            ReferenceMealDetector(),
            KalmanCusumDetector(id: MealDetectorChoice.cusumBase.rawValue, label: "CUSUM base", settings: settings.base),
            KalmanCusumDetector(id: MealDetectorChoice.cusumHabits.rawValue, label: "CUSUM + habitudes",
                                settings: settings.withHabits)
        ])
    }
}

/// Détecteur qui alimente la décision de repas (phase H). Défaut : la référence actuelle.
public enum MealDetectorChoice: String, Codable, CaseIterable, Sendable {
    case reference, cusumBase = "cusum-base", cusumHabits = "cusum-habits"

    public var label: String {
        switch self {
        case .reference: return "Détection actuelle (montée sur 15 min)"
        case .cusumBase: return "Kalman + CUSUM"
        case .cusumHabits: return "Kalman + CUSUM + habitudes"
        }
    }
}

extension MealDetectorChoice {
    /// Configuration à l’écran, sans présumer que la dernière boucle a eu à confirmer une montée.
    func confirmationDescription(settings: MealDetectorSettings) -> String {
        if self == .reference {
            return "La pente glycémique sur 15 minutes sert à confirmer une montée."
        }
        if settings.validated {
            return "Si une montée doit être confirmée, le moteur consulte le signal récent de \(label)."
        }
        return "\(label) reste en observation. Les réglages du détecteur ne sont pas validés. La pente glycémique sur 15 minutes sert à confirmer une montée."
    }
}

/// Écran « Détection des repas » (V106, lot S) : quel détecteur confirme réellement la montée, et ce qu'il manque
/// pour que le détecteur choisi le fasse. Lecture seule de l'état : la condition est celle du moteur
/// (`GhostConnector.record` : un choix autre que la référence ET des réglages validés), jamais plus permissive.
struct MealDetectorService: Equatable {
    /// État des réglages calibrés lus sur l'iPhone.
    enum Calibration: Equatable {
        /// Aucun fichier de réglages calibrés.
        case missing
        /// Fichier présent mais illisible.
        case unreadable
        /// Fichier lisible, sans date de calibrage : rien à valider.
        case undated
        /// Réglages calibrés et datés, en attente de validation : l'écran affiche le bouton de validation.
        case awaitingValidation
        /// Réglages validés.
        case validated
    }

    let chosen: MealDetectorChoice
    let calibration: Calibration
    /// Le fichier calibré porte la comparaison mesurée pour le détecteur choisi : l'écran l'affiche sous la consigne.
    let comparisonShown: Bool

    init(choice: MealDetectorChoice, calibration read: MealCalibrationRead) {
        chosen = choice
        comparisonShown = read.settings.comparison?.verdict(for: choice) != nil
        switch read {
        case .absent: calibration = .missing
        case .unreadable: calibration = .unreadable
        case .loaded(let settings):
            if settings.validated {
                calibration = .validated
            } else {
                calibration = settings.calibratedAt == nil ? .undated : .awaitingValidation
            }
        }
    }

    /// Détecteur qui confirme réellement la montée dans la décision.
    var inService: MealDetectorChoice {
        chosen != .reference && calibration == .validated ? chosen : .reference
    }

    /// Ce qu'il reste à faire pour que le détecteur choisi confirme la montée ; nil s'il ne manque rien.
    var nextStep: String? {
        guard chosen != .reference else { return nil }
        let goal = "Pour mettre \(chosen.label) en service, "
        let button = " Le bouton de validation s’affichera ensuite dans cette section."
        switch calibration {
        case .validated:
            return nil
        case .missing:
            return goal + "des réglages calibrés doivent d’abord être copiés sur cet iPhone." + button
        case .unreadable:
            return goal + "le fichier de calibrage illisible doit d’abord être remplacé : des réglages calibrés "
                + "doivent être copiés sur cet iPhone." + button
        case .undated:
            return goal + "des réglages calibrés et datés doivent d’abord être copiés sur cet iPhone." + button
        case .awaitingValidation:
            return goal + "touche « Valider les réglages calibrés du détecteur » en bas de cette section (Face ID). "
                + (comparisonShown ? "Lis d’abord la comparaison avec la détection actuelle, affichée ci-dessous."
                    : "À faire seulement après la comparaison avec la détection actuelle sur l’historique.")
        }
    }
}

// MARK: - Référence

/// La détection actuelle (`MealPlanner` : pente sur 15 min ≥ seuil dans la fenêtre habituelle, sinon ≥ seuil plus
/// fort et glycémie > 140), encapsulée SANS changer son comportement, pour le banc d'essai et les comparaisons.
/// Comme le fantôme : un repas saisi n'arrête pas la détection ; un épisode dure 3 h (pas de nouvelle détection).
/// Les verrous de sécurité ne sont pas rejoués ici (ils bloquent les doses, pas la détection).
public final class ReferenceMealDetector: MealDetector {
    public let id = MealDetectorChoice.reference.rawValue
    public let label = "Référence (actuelle)"
    let settings: AlgorithmSettings

    struct State: Codable { var lastDetection: Date? }
    var state = State()

    public init(settings: AlgorithmSettings = .default) {
        self.settings = settings
    }

    public func step(_ input: MealDetectorInput) -> [MealDetection] {
        let now = input.date
        if let last = state.lastDetection, now < last.addingTimeInterval(MealPlanner.episodeHours * 3600) { return [] }
        let past = input.glucose.filter { $0.date <= now && $0.mgdl.isFinite }.sorted { $0.date < $1.date }
        guard let current = past.last?.mgdl else { return [] }
        let slope15 = SafetyLocks.glucoseSlope(past, over: 15, at: now)
        let kind = DayKind.of(now, timeZone: input.timeZone)
        let windowed = input.habits.compactMap { h -> (habit: MealHabit, start: Date)? in
            guard h.dayKind == kind, let start = MealPlanner.startDate(h, on: now, timeZone: input.timeZone),
                  MealPlanner.isInWindow(now, start: start) else { return nil }
            return (h, start)
        }.min { abs($0.start.timeIntervalSince(now)) < abs($1.start.timeIntervalSince(now)) }
        guard MealPlanner.riseConfirmed(slope15, current: current, inWindow: windowed != nil, settings: settings) else {
            return []
        }
        state.lastDetection = now
        if let (habit, start) = windowed {
            return [MealDetection(detector: id, estimatedStart: min(start, now), detectedAt: now,
                                  carbs: habit.estimatedCarbs, confidence: habit.insufficientHistory ? 0.6 : 0.8)]
        }
        // Hors des heures habituelles : alerte « l'utilisateur mange-t-il ? », aucune taille.
        return [MealDetection(detector: id, estimatedStart: now.addingTimeInterval(-MealPlanner.windowBefore * 60),
                              detectedAt: now, carbs: nil, confidence: 0.4)]
    }

    public func exportState() -> Data? { try? JSONEncoder().encode(state) }
    public func importState(_ data: Data) { if let s = try? JSONDecoder().decode(State.self, from: data) { state = s } }
}


/// Instantané en mémoire de la dernière boucle calculée par le connecteur.
/// Le rejeu et les calculs isolés ne publient rien. La sonde ne décide jamais de la sortie.
public struct MealDetectorSnapshot: Sendable, Equatable {
    public let choice: MealDetectorChoice
    public let calibration: MealCalibrationRead
    public let observed: MealDetectorSettings?
    public let date: Date
    public let live: Bool
    public let hasDayChanges: Bool
    public let supplied: Bool?
    enum Consultation: Equatable, Sendable {
        case none, anticipation, slope(Bool), detector(Bool)
    }
    var consultation: Consultation = .none
    var sharedSchedule: Bool? = nil
    var lunchTime: String? = nil

    var origin: String {
        switch consultation {
        case .none: return "Le moteur n’a pas demandé de confirmation de montée."
        case .anticipation: return "Le moteur a retenu l’anticipation horaire sans consulter la confirmation de montée."
        case .slope(let yes):
            return "Pente sur 15 minutes. " + (yes ? "Montée confirmée." : "Montée non confirmée.")
        case .detector(let yes):
            return choice.label + (yes ? " a fourni un signal positif." : " a fourni un signal négatif.")
        }
    }

    var observation: String {
        guard let observed else { return "Le calcul des détecteurs n’est pas confirmé." }
        let v = observed.calibratedAt == nil ? "par défaut" : "de version \(observed.version)"
        let mismatch = observed.base != calibration.settings.base
        return "Les trois détecteurs ont tourné avec les réglages " + v + "."
            + (mismatch ? " Attention, les paramètres en mémoire diffèrent de ceux du fichier." : "")
    }
    var route: String {
        if choice == .reference { return "La référence était sélectionnée." }
        if supplied != nil { return choice.label + " a transmis son résultat au moteur." }
        return choice.label + " est resté en observation. " + calibration.label
    }
    var schedule: String {
        guard let sharedSchedule else { return "La comparaison des horaires est indisponible." }
        guard sharedSchedule else { return "Les horaires de CUSUM et du planificateur diffèrent." }
        let lunch = lunchTime.map { " Déjeuner prévu à " + $0 + "." } ?? " Aucun horaire de déjeuner pour ce jour."
        return "CUSUM et le planificateur utilisent les mêmes horaires." + lunch
    }
}

public enum MealDetectorDiagnostics {
    private final class Probe: @unchecked Sendable {
        let lock = NSLock()
        private var value: MealDetectorSnapshot.Consultation = .none
        func set(_ v: MealDetectorSnapshot.Consultation) { lock.withLock { value = v } }
        private var plan: [MealHabit]?
        func setPlan(_ habits: [MealHabit]) { lock.withLock { plan = habits } }
        func readPlan() -> [MealHabit]? { lock.withLock { plan } }
        func read() -> MealDetectorSnapshot.Consultation { lock.withLock { value } }
    }
    @TaskLocal private static var current: Probe?
    private final class Latest: @unchecked Sendable {
        let lock = NSLock()
        private var value: MealDetectorSnapshot?
        func store(_ v: MealDetectorSnapshot) { lock.withLock { value = v } }
        func read() -> MealDetectorSnapshot? { lock.withLock { value } }
    }
    private static let latest = Latest()
    static var last: MealDetectorSnapshot? { latest.read() }
    static let didChange = Notification.Name("Gluciprote.MealDetectorDiagnostics")
    static func recordPlan(_ habits: [MealHabit]) { current?.setPlan(habits) }
    static func record(_ value: MealDetectorSnapshot.Consultation) { current?.set(value) }

    /// Ne pas déduire une consultation de la seule présence de mealDetectorRise.
    public static func observing<T>(_ input: GhostInput, choice: MealDetectorChoice,
                                    calibration: MealCalibrationRead, observed: MealDetectorSettings?,
                                    live: Bool, daySchedule: [MealHabit]? = nil, operation: () -> T) -> T {
        let probe = Probe()
        let output = $current.withValue(probe, operation: operation)
        var result = MealDetectorSnapshot(choice: choice, calibration: calibration, observed: observed,
                                          date: input.date, live: live, hasDayChanges: !(input.mealChanges ?? []).isEmpty,
                                          supplied: input.mealDetectorRise, consultation: probe.read())
        if let plan = probe.readPlan(), let daySchedule {
            let kind = DayKind.of(input.date, timeZone: input.timeZone)
            func times(_ habits: [MealHabit]) -> [String: DateComponents] {
                var out: [String: DateComponents] = [:]
                for h in habits where h.dayKind == kind { out[h.moment.rawValue] = h.usualStart }
                return out
            }
            let planned = times(plan)
            result.sharedSchedule = planned == times(daySchedule)
            if let lunch = planned[MealMoment.lunch.rawValue], let h = lunch.hour, let m = lunch.minute {
                result.lunchTime = String(format: "%d h %02d", h, m)
            }
        }
        latest.store(result)
        DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
        return output
    }
}
