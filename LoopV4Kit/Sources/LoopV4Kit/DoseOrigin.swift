import Foundation

// Origine d'un envoi d'insuline et règles qui en découlent (points 58, 60, 61). Logique pure : rien n'est envoyé ici.
// Le pas de 5 U et le verrou de nuit ne valent que pour ce que Loop envoie seul ; une décision de l'utilisateur part
// entière, y compris la nuit, sous le seul plafond de 25 U (BolusCeiling) et le bolus maximum de Loop.

public enum DoseOrigin: String, Codable, CaseIterable, Equatable, Sendable {
    case automaticMealPart, automaticCorrection
    case enteredMeal, usualDoseAccepted, iAmEating, sendRemainder, aboutToEat

    /// Dose décidée par un geste de l'utilisateur.
    public var isUserDecision: Bool {
        switch self {
        case .automaticMealPart, .automaticCorrection: return false
        case .enteredMeal, .usualDoseAccepted, .iAmEating, .sendRemainder, .aboutToEat: return true
        }
    }

    /// Pas maximal d'un envoi : 5 U pour ce qui part seul, aucun pour une décision de l'utilisateur.
    public var maximumStep: Double? { isUserDecision ? nil : AutoMealDosing.maximumStep }

    /// Plafond d'un envoi seul : 5 U automatique, 25 U (`BolusCeiling.limit`) pour une décision de l'utilisateur.
    public func exceedsSingleSend(units: Double) -> Bool {
        guard units.isFinite else { return true }
        return units > (maximumStep ?? BolusCeiling.limit)
    }

    /// La nuit (0 h – 6 h) ne bloque que ce qui part seul.
    public func nightBlocks(now: Date, timeZone: TimeZone) -> Bool {
        !isUserDecision && NightWindow.contains(now, timeZone: timeZone)
    }

    public enum FaceIDReason: Equatable, Sendable {
        case highInsulinOnBoard, lowGlucose, lowForecast
        /// Valeur illisible : dans le doute, on demande.
        case unknownInsulinOnBoard, unknownGlucose
        /// Verrous V2 (prévision sous 90) et V3 (baisse rapide) : à confirmer, jamais un abandon.
        case lowPredictionLock, falling
    }

    /// Prévision minimale sous laquelle la dose est à confirmer (ambiguïté 15 : constante existante, 70 mg/dL).
    public static let lowForecastLimit = 70.0

    /// Face ID exigé : insuline active au-dessus de 18 U, glycémie sous le plancher de 90 ou prévision sous 70.
    /// Une prévision inconnue n'exige rien à elle seule ; une glycémie ou une insuline active inconnue exige (prudence).
    public static func faceIDReasons(insulinOnBoard: Double?, glucose: Double?, forecastMinimum: Double?) -> [FaceIDReason] {
        var reasons: [FaceIDReason] = []
        if let iob = insulinOnBoard, iob.isFinite {
            if iob > AutoMealDosing.mealInsulinOnBoardLimit { reasons.append(.highInsulinOnBoard) }
        } else { reasons.append(.unknownInsulinOnBoard) }
        if let glucose, glucose.isFinite {
            if glucose < AnnouncedMeal.glucoseFloor { reasons.append(.lowGlucose) }
        } else { reasons.append(.unknownGlucose) }
        if let forecastMinimum, forecastMinimum.isFinite, forecastMinimum < lowForecastLimit { reasons.append(.lowForecast) }
        return reasons
    }
}
