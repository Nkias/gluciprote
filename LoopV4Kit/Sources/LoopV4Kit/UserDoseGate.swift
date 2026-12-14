import Foundation

// Points 58, 60, 61 : contrôle d'un envoi décidé par l'utilisateur (repas saisi, « Je vais manger », « Envoyer le
// reste »). Logique pure. Le pas de 5 U et le verrou de nuit ne valent pas ici ; restent le bolus maximum de Loop, le
// plafond de 25 U (`BolusCeiling.limit`) et l'exigence de Face ID (insuline active, glycémie basse, prévision basse).

public enum UserDoseGate {
    public enum Verdict: Equatable, Sendable {
        case allowed
        case refused(String)
        /// La dose est bloquée tant qu'elle n'est pas confirmée avec Face ID ; confirmée, elle part entière.
        case needsFaceID([DoseOrigin.FaceIDReason])
    }

    /// Origine effective d'un envoi : celle de la proposition, sinon « dose indiquée » = repas saisi ; sinon automatique.
    public static func origin(of proposal: BolusProposal, isCorrection: Bool) -> DoseOrigin {
        if let origin = proposal.origin { return origin }
        if proposal.unitsIndicated == true { return .enteredMeal }
        return isCorrection ? .automaticCorrection : .automaticMealPart
    }

    /// Prévision minimale sur les 4 prochaines heures ; nil si aucune valeur lisible.
    public static func forecastMinimum(_ predicted: [GlucosePoint], now: Date, horizon: TimeInterval = 4 * 3600) -> Double? {
        predicted.filter { $0.mgdl.isFinite && $0.date >= now && $0.date <= now.addingTimeInterval(horizon) }
            .map(\.mgdl).min()
    }

    public static func evaluate(origin: DoseOrigin, mode: LoopMode, units: Double, maxBolus: Double?,
                                insulinOnBoard: Double?, glucose: Double?, forecastMinimum: Double?,
                                faceIDConfirmed: Bool = false) -> Verdict {
        guard origin.isUserDecision else { return .refused("ce n'est pas une décision de l'utilisateur.") }
        guard mode == .closed else { return .refused("la boucle n'est plus en mode fermé.") }
        guard units.isFinite, units > 0, !origin.exceedsSingleSend(units: units) else {
            return .refused("la dose doit être comprise entre 0 et \(LoopActions.number(BolusCeiling.limit)) U.")
        }
        guard let maxBolus, maxBolus.isFinite, maxBolus > 0, units <= maxBolus + 1e-9 else {
            return .refused("la dose dépasse le bolus maximum de Loop (ou il est illisible).")
        }
        let reasons = DoseOrigin.faceIDReasons(insulinOnBoard: insulinOnBoard, glucose: glucose, forecastMinimum: forecastMinimum)
        if !reasons.isEmpty, !faceIDConfirmed { return .needsFaceID(reasons) }
        return .allowed
    }

    public static func faceIDText(_ reasons: [DoseOrigin.FaceIDReason], units: Double) -> String {
        let why = reasons.map { reason -> String in
            switch reason {
            case .highInsulinOnBoard: return "insuline active au-dessus de \(LoopActions.number(AutoMealDosing.mealInsulinOnBoardLimit)) U"
            case .lowGlucose: return "glycémie basse"
            case .lowForecast: return "prévision sous \(Int(DoseOrigin.lowForecastLimit)) mg/dL"
            case .unknownInsulinOnBoard: return "insuline active inconnue"
            case .unknownGlucose: return "glycémie inconnue"
            }
        }.joined(separator: ", ")
        return "Dose de \(LoopActions.number(units)) U à confirmer avec Face ID (\(why)) : rien n'est envoyé seul."
    }
}
