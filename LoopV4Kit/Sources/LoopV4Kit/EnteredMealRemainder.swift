import Foundation

// Point 59 : reste à envoyer quand un repas est saisi pendant un repas automatique. Fonction pure.
// Total = glucides ÷ ratio + (glycémie du début − cible) ÷ sensibilité − insuline active hors repas du début ;
// reste = total − déjà envoyé. Jamais la glycémie ni l'insuline active du moment. Seule une prévision sous 70 réduit.

public struct EnteredMealRemainder: Equatable, Sendable {
    public var total: Double
    public var alreadySent: Double
    /// Reste à envoyer en une fois, plafonné (bolus maximum de Loop, 25 U) et arrondi vers le bas au pas de la pompe.
    public var remaining: Double
    /// Ce qui dépasse le plafond : à valider avec Face ID, jamais envoyé seul.
    public var surplus: Double
    /// Déjà envoyé au moins égal au total : plus rien à envoyer, l'épisode se clôt.
    public var closesEpisode: Bool
    /// Motif lisible quand le reste a été réduit ou n'a pas pu être calculé ; nil sinon.
    public var reductionReason: String?
    /// Valeurs de début absentes (ambiguïté 5) : correction nulle et insuline active du moment déduite en entier.
    public var usedMissingStartValues: Bool
}

public enum EnteredMealRemainderPolicy {
    /// - Parameters:
    ///   - startGlucose, startInsulinOnBoard: valeurs du début de l'épisode (nil : épisode ancien).
    ///   - currentInsulinOnBoard: sert seulement quand `startInsulinOnBoard` est absent.
    ///   - forecastMinimum: prévision au moment de la saisie.
    public static func compute(carbs: Double, carbRatio: Double, startGlucose: Double?, target: Double,
                               sensitivity: Double, startInsulinOnBoard: Double?, currentInsulinOnBoard: Double?,
                               alreadySent: Double, forecastMinimum: Double?, maxBolus: Double?) -> EnteredMealRemainder {
        func blocked(_ reason: String) -> EnteredMealRemainder {
            EnteredMealRemainder(total: 0, alreadySent: alreadySent, remaining: 0, surplus: 0, closesEpisode: false,
                                 reductionReason: reason, usedMissingStartValues: false)
        }
        guard carbs.isFinite, carbs >= 0, carbRatio.isFinite, carbRatio > 0, sensitivity.isFinite, sensitivity > 0,
              target.isFinite, alreadySent.isFinite, alreadySent >= 0 else {
            return blocked("réglages ou glucides illisibles : aucune insuline envoyée.")
        }
        var missing = false
        var correction = 0.0
        if let startGlucose, startGlucose.isFinite, startGlucose > 0 {
            correction = (startGlucose - target) / sensitivity
        } else { missing = true }
        var insulinOnBoard = 0.0
        if let startInsulinOnBoard, startInsulinOnBoard.isFinite {
            insulinOnBoard = max(0, startInsulinOnBoard)
        } else if let current = currentInsulinOnBoard, current.isFinite {
            insulinOnBoard = max(0, current)
            missing = true
        } else {
            return blocked("insuline active illisible : aucune insuline envoyée.")
        }
        let total = max(0, carbs / carbRatio + correction - insulinOnBoard)
        var remaining = total - alreadySent
        var reason: String?
        if remaining > 0, let forecastMinimum, forecastMinimum.isFinite, forecastMinimum < DoseOrigin.lowForecastLimit {
            let cut = (DoseOrigin.lowForecastLimit - forecastMinimum) / sensitivity
            remaining = max(0, remaining - cut)
            reason = "la prévision passe sous \(Int(DoseOrigin.lowForecastLimit)) mg/dL : reste réduit de \(LoopActions.number(AutoMealDosing.roundDown(cut))) U."
        }
        if missing { reason = (reason.map { $0 + " " } ?? "") + "Valeurs du début du repas absentes : correction ignorée, insuline active actuelle déduite." }
        let covered = alreadySent >= total - 1e-9
        guard remaining > 0 else {
            return EnteredMealRemainder(total: total, alreadySent: alreadySent, remaining: 0, surplus: 0,
                                        closesEpisode: covered, reductionReason: reason, usedMissingStartValues: missing)
        }
        guard let split = AutoMealCeiling.split(total: remaining, maxBolus: maxBolus) else {
            return EnteredMealRemainder(total: total, alreadySent: alreadySent, remaining: 0, surplus: 0,
                                        closesEpisode: false, reductionReason: "bolus maximum illisible : aucune insuline envoyée.",
                                        usedMissingStartValues: missing)
        }
        return EnteredMealRemainder(total: total, alreadySent: alreadySent, remaining: split.capped, surplus: split.surplus,
                                    closesEpisode: false, reductionReason: reason, usedMissingStartValues: missing)
    }
}
