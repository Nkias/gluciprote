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
