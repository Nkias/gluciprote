import Foundation

// Repas dont la dose entière exige Face ID parce que la prévision est basse (décision de conception, point 25, volet 2) :
// une part sûre maintenant, le reste 25 min plus tard, revérifié. Logique pure, rien n'est envoyé ici.

/// Dose de repas à confirmer alors qu'une part sûre existe : ce que l'écran propose, et ce qui est revérifié au toucher.
public struct MealDoseChoice: Equatable, Sendable {
    public let id: UUID
    /// Demande de repas saisi, pour rattacher la dose confirmée par la pompe. nil : reste d'un repas automatique.
    public let requestID: UUID?
    public let total: Double
    public let safe: Double
    public let date: Date

    public init(id: UUID = UUID(), requestID: UUID?, total: Double, safe: Double, date: Date) {
        self.id = id
        self.requestID = requestID
        self.total = total
        self.safe = safe
        self.date = date
    }

    /// Dose qui part au toucher : la plus petite de celle affichée et de celle recalculée sur la prévision du moment.
    /// nil : un bolus est parti depuis (ou les bolus sont illisibles), choix trop ancien ou plus de part sûre.
    public func confirmedPart(recalculated: Double?, bolusSince: Double?, now: Date) -> Double? {
        guard now >= date.addingTimeInterval(-60), now.timeIntervalSince(date) < UserDoseGate.confirmationHold,
              let bolusSince, bolusSince.isFinite, bolusSince <= 0,
              let recalculated, recalculated.isFinite, recalculated > 0 else { return nil }
        return min(safe, recalculated)
    }
}

public enum SafeMealPart {
    /// Le reste part 20 à 30 min après la première part.
    public static let restDelayMinutes = 25
    /// Aucune glycémie prévue ne doit passer sous ce seuil avec la part sûre.
    public static let floor = SplitBolusPlan.forecastFloorMgdl
    public static let horizon: TimeInterval = 4 * 3600
    /// Prévision plus vieille que cela : aucune part sûre n'est calculée.
    public static let forecastMaxAge = SplitBolusRunner.forecastMaxAge
    /// Pic d'action le plus précoce connu de l'app (insuline ultra-rapide) : l'effet est compté tôt, donc jamais sous-estimé.
    static let peakMinutes = 55.0
    static let durationHours = 6.0

    /// Part de l'action d'une dose déjà exercée après `minutes` (0 à 1).
    static func effect(afterMinutes minutes: Double) -> Double {
        guard minutes > 0 else { return 0 }
        guard minutes < durationHours * 60 else { return 1 }
        let left = OrefInputs.total([.init(ms: 0, insulin: 1)], at: minutes * 60_000, diaHours: durationHours, peak: peakMinutes).iob
        return min(1, max(0, 1 - left))
    }

    /// Plus grande dose qui laisse toute la prévision au-dessus de 70, arrondie vers le bas au pas de la pompe, et au plus la
    /// moitié de la dose (il reste toujours une seconde part). nil : aucune part sûre à proposer.
    public static func units(total: Double, predicted: [GlucosePoint], forecastDate: Date, sensitivity: Double, now: Date) -> Double? {
        guard total.isFinite, total > 0, sensitivity.isFinite, sensitivity > 0,
              abs(now.timeIntervalSince(forecastDate)) <= forecastMaxAge else { return nil }
        let points = predicted.filter { $0.date >= now && $0.date <= now.addingTimeInterval(horizon) }
        guard !points.isEmpty, points.allSatisfy({ $0.mgdl.isFinite }) else { return nil }
        var limit = total / 2
        for point in points {
            let margin = point.mgdl - floor
            guard margin > 0 else { return nil }
            let effect = effect(afterMinutes: point.date.timeIntervalSince(now) / 60)
            if effect > 0 { limit = min(limit, margin / (sensitivity * effect)) }
        }
        let steps = (limit / SplitBolusPlan.pumpStepUnits + 1e-9).rounded(.down)
        guard steps >= 1 else { return nil }
        return steps * SplitBolusPlan.pumpStepUnits
    }

    /// Seuls motifs pour lesquels une part sûre a un sens : la prévision basse. Glycémie basse, baisse rapide, insuline active
    /// élevée ou valeur inconnue : Face ID ou rien.
    public static func isOffered(for reasons: [DoseOrigin.FaceIDReason]) -> Bool {
        !reasons.isEmpty && reasons.allSatisfy { $0 == .lowForecast || $0 == .lowPredictionLock }
    }

    public static func choiceText(total: Double, safe: Double) -> String {
        "La prévision est basse : la dose entière (\(LoopActions.number(total)) U) demande ta confirmation avec Face ID. "
            + "Tu peux aussi envoyer \(LoopActions.number(safe)) U maintenant et laisser Loop revérifier la prévision avant "
            + "d'envoyer le reste (\(LoopActions.number(total - safe)) U) dans \(restDelayMinutes) min. Si la prévision est alors sous "
            + "\(Int(floor)) mg/dL, Loop te demande de valider : sans ta validation, le reste n'est pas envoyé."
    }
}
