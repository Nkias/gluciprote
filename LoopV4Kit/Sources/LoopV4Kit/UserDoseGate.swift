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

    /// Verrous qui demandent Face ID au lieu de refuser une dose décidée par l'utilisateur (décision de conception, point 61 ;
    /// appliqué). Tous les autres verrous refusent toujours.
    public static let confirmableLocks: Set<SafetyLock> = [.lowPrediction, .falling]

    /// Verrous écartés avant l'envoi, selon qui décide (points 58, 60, 61). Une décision de l'utilisateur n'est arrêtée ni
    /// par la nuit, ni par 8 U d'insuline active ; prévision basse, baisse rapide et plus de 18 U exigent Face ID
    /// (`evaluate`, à appeler avant tout envoi). Une part automatique de repas n'écarte que les 8 U, jamais hors repas.
    public static func ignoredLocks(userDecision: Bool, episodePart: Bool, offMeal: Bool) -> Set<SafetyLock> {
        if userDecision { return confirmableLocks.union([.highIOB, .night]) }
        return episodePart && !offMeal ? [.highIOB] : []
    }

    /// La nuit n'arrête que les envois automatiques, quel que soit le mode de la boucle (décision de conception).
    public static func nightIgnored(origin: DoseOrigin?) -> Set<SafetyLock> { origin?.isUserDecision == true ? [.night] : [] }

    /// Dose encore à confirmer après des envois faits depuis la demande de Face ID : jamais deux fois la même insuline.
    /// `bolusSince` : tous les bolus lus depuis la demande ; `partsSince` : parts envoyées, peut-être pas encore lues.
    /// nil : bolus illisibles, rien n'est proposé.
    public static func stillToConfirm(requested: Double, bolusSince: Double?, partsSince: Double) -> Double? {
        guard requested.isFinite, let bolusSince, bolusSince.isFinite, partsSince.isFinite else { return nil }
        return AutoMealDosing.roundDown(max(0, requested - max(0, bolusSince, partsSince)))
    }

    /// Pendant que l'écran Bolus attend la confirmation, aucune part ni correction automatique ; 30 min au plus.
    public static let confirmationHold: TimeInterval = 30 * 60
    public static func confirmationSuspends(openedAt: Date?, now: Date) -> Bool {
        guard let openedAt else { return false }
        return now.timeIntervalSince(openedAt) < confirmationHold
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
                                activeLocks: Set<SafetyLock> = [], faceIDConfirmed: Bool = false) -> Verdict {
        guard origin.isUserDecision else { return .refused("ce n'est pas une décision de l'utilisateur.") }
        guard mode == .closed else { return .refused("la boucle n'est plus en mode fermé.") }
        guard units.isFinite, units > 0, !origin.exceedsSingleSend(units: units) else {
            return .refused("la dose doit être comprise entre 0 et \(LoopActions.number(BolusCeiling.limit)) U.")
        }
        guard let maxBolus, maxBolus.isFinite, maxBolus > 0, units <= maxBolus + 1e-9 else {
            return .refused("la dose dépasse le bolus maximum de Loop (ou il est illisible).")
        }
        var reasons = DoseOrigin.faceIDReasons(insulinOnBoard: insulinOnBoard, glucose: glucose, forecastMinimum: forecastMinimum)
        if activeLocks.contains(.lowPrediction), !reasons.contains(.lowForecast) { reasons.append(.lowPredictionLock) }
        if activeLocks.contains(.falling) { reasons.append(.falling) }
        if !reasons.isEmpty, !faceIDConfirmed { return .needsFaceID(reasons) }
        return .allowed
    }

    public static func faceIDText(_ reasons: [DoseOrigin.FaceIDReason], units: Double) -> String {
        let why = reasons.map { reason -> String in
            switch reason {
            case .highInsulinOnBoard: return "insuline active au-dessus de \(LoopActions.number(AutoMealDosing.mealInsulinOnBoardLimit)) U"
            case .lowGlucose: return "glycémie basse"
            case .lowForecast: return "prévision sous \(Int(DoseOrigin.lowForecastLimit)) mg/dL"
            case .lowPredictionLock: return "prévision sous \(Int(SafetyLocks.lowPredictionLimit)) mg/dL"
            case .falling: return "glycémie en baisse rapide"
            case .unknownInsulinOnBoard: return "insuline active inconnue"
            case .unknownGlucose: return "glycémie inconnue"
            }
        }.joined(separator: ", ")
        return "Dose de \(LoopActions.number(units)) U à confirmer avec Face ID (\(why)) : rien n'est envoyé seul."
    }
}
