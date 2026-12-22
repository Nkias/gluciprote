// Dose de repas mise en attente pendant un bolus en cours (point 65). Fonctions pures : l'instant est un paramètre,
// rien n'est envoyé à la pompe ici. Le branchement dans Loop (compte à rebours de 12 s en boucle fermée) est ailleurs.
import Foundation

/// Dose de repas en attente de la fin d'un bolus. Persistable.
public struct MealDoseHold: Codable, Equatable, Sendable {
    public var id: String
    public var carbs: Double
    public var mealDate: Date
    public var holdStart: Date
    /// Fin estimée du bolus en cours au moment de la mise en attente (`BolusInProgress.estimatedEnd`).
    public var estimatedBolusEnd: Date
    /// Vrai : l'utilisateur a lui-même indiqué la dose. Elle repart telle quelle à la fin du bolus (ni recalcul, ni minimum).
    public var unitsIndicated: Bool
    /// Vrai : l'attente ne vient pas d'un bolus mais de données de Loop trop anciennes (repas saisi, 14/12/2026).
    /// La dose attend la prochaine boucle, au plus `freshDataLifetime`.
    public var waitsForFreshData: Bool
    /// Vrai : prévision basse calculée SANS ce repas (V103, dîner). Ses glucides sont écrits d'abord, la dose est
    /// ensuite jugée sur une prévision qui les contient.
    public var waitsForMealForecast: Bool
    /// Écriture des glucides dans Loop, signalée par Gluciprote ; nil : pas encore écrits.
    public var carbsWrittenAt: Date?

    public init(id: String, carbs: Double, mealDate: Date, holdStart: Date, estimatedBolusEnd: Date,
                unitsIndicated: Bool = false, waitsForFreshData: Bool = false, waitsForMealForecast: Bool = false,
                carbsWrittenAt: Date? = nil) {
        self.unitsIndicated = unitsIndicated
        self.waitsForMealForecast = waitsForMealForecast
        self.carbsWrittenAt = carbsWrittenAt
        self.waitsForFreshData = waitsForFreshData
        self.id = id
        self.carbs = carbs
        self.mealDate = mealDate
        self.holdStart = holdStart
        self.estimatedBolusEnd = estimatedBolusEnd
    }
}

extension MealDoseHold {
    private enum CodingKeys: String, CodingKey {
        case id, carbs, mealDate, holdStart, estimatedBolusEnd, unitsIndicated, waitsForFreshData, waitsForMealForecast
        case carbsWrittenAt
    }

    /// Décodage tolérant : un état enregistré avant l'indicateur n'a pas la clé, la dose est alors non indiquée.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try container.decode(String.self, forKey: .id),
                  carbs: try container.decode(Double.self, forKey: .carbs),
                  mealDate: try container.decode(Date.self, forKey: .mealDate),
                  holdStart: try container.decode(Date.self, forKey: .holdStart),
                  estimatedBolusEnd: try container.decode(Date.self, forKey: .estimatedBolusEnd),
                  unitsIndicated: try container.decodeIfPresent(Bool.self, forKey: .unitsIndicated) ?? false,
                  waitsForFreshData: try container.decodeIfPresent(Bool.self, forKey: .waitsForFreshData) ?? false,
                  waitsForMealForecast: try container.decodeIfPresent(Bool.self, forKey: .waitsForMealForecast) ?? false,
                  carbsWrittenAt: try container.decodeIfPresent(Date.self, forKey: .carbsWrittenAt))
    }
}

/// Sort d'une dose en attente à une boucle donnée.
public enum MealDoseHoldDecision: Equatable, Sendable {
    /// Rien ne part, l'attente continue.
    case wait
    /// Dose recalculée à envoyer par le circuit ordinaire (en boucle fermée : compte à rebours de 12 s annulable).
    case propose(units: Double)
    /// L'attente s'arrête, rien n'est envoyé ; la raison est un message affichable.
    case abandon(reason: String)
}

public enum MealDoseHoldPolicy {
    /// Délai d'expiration après la fin estimée du bolus, en minutes.
    public static let expirationMinutesAfterEstimatedEnd: Double = 10
    private static let secondsPerMinute: Double = 60

    public static let waitingText = "en attente de la fin du bolus"
    public static let manualBolusAbandonText = "Bolus fait dans Loop : dose Gluciprote abandonnée ; glucides enregistrés dans Loop"
    public static let expiredAbandonText = "Bolus non lu comme terminé 10 min après sa fin estimée : dose Gluciprote abandonnée ; glucides enregistrés dans Loop"
    public static let invalidIndicatedAbandonText = "Dose indiquée invalide : dose Gluciprote abandonnée ; glucides enregistrés dans Loop"
    public static let changedIndicatedAbandonText = "Dose confirmée différente de celle indiquée : abandonnée ; glucides enregistrés dans Loop"
    public static let blockedAgainAbandonText = "Dose recalculée bloquée à nouveau (bolus ou verrou) : abandonnée ; glucides enregistrés dans Loop"
    public static let zeroDoseAbandonText = "Dose recalculée à 0 U : dose Gluciprote abandonnée ; glucides enregistrés dans Loop"

    // MARK: - Données de Loop trop anciennes (repas saisi, 14/12/2026)

    /// Textes de refus de Loop quand seules les données manquent ou ont plus de 10 min (source unique, reprise par
    /// `BolusProposalCenter.realRefusal`).
    public static let noLoopYetText = "Loop n'a pas encore tourné depuis son ouverture : attends la prochaine boucle."
    public static let staleDataText = "Données de Loop trop anciennes ou illisibles : attends la prochaine boucle."
    public static let freshDataWaitingText = "Dose en attente de la prochaine boucle de Loop"
    /// Attente maximale de données fraîches, après la demande.
    public static let freshDataLifetime: TimeInterval = 5 * 60
    public static let freshDataExpiredText = "Données de Loop restées trop anciennes ou illisibles plus de 5 min : dose Gluciprote abandonnée ; glucides enregistrés dans Loop"

    // MARK: - Prévision calculée sans le repas (V103)

    public static let mealForecastWaitingText = "Dose en attente de la prévision avec ce repas"
    /// Une fois la prévision reçue, temps laissé au délai annulable de 12 s et à la confirmation.
    public static let mealForecastLifetime: TimeInterval = MealForecastFreshness.lifetime + 4 * 60

    /// La dose attend une prévision contenant le repas quand Face ID n'est demandé QUE pour une prévision basse.
    public static func shouldWaitForMealForecast(_ verdict: UserDoseGate.Verdict) -> Bool {
        guard case .needsFaceID(let reasons) = verdict else { return false }
        return SafeMealPart.isOffered(for: reasons)
    }

    /// Vrai quand le motif du refus est seulement l'absence ou l'âge des données (aucun autre contrôle n'est en cause).
    public static func isStaleDataRefusal(_ why: String?) -> Bool {
        why == noLoopYetText || why == staleDataText
    }

    /// Données encore trop anciennes à l'instant `now` : on attend, puis on abandonne après 5 min avec le motif réel.
    public static func staleDataDecision(hold: MealDoseHold, now: Date) -> MealDoseHoldDecision {
        now >= expiration(of: hold) ? .abandon(reason: expiredReason(of: hold)) : .wait
    }

    public static let mealForecastBlockedText = "Dose restée bloquée par une sécurité de Loop pendant l'attente : dose Gluciprote abandonnée ; glucides enregistrés dans Loop"

    static func expiredReason(of hold: MealDoseHold, forecastDate: Date? = nil) -> String {
        if hold.waitsForMealForecast {
            return MealForecastFreshness.includesMeal(forecastDate: forecastDate, carbsWrittenAt: hold.carbsWrittenAt)
                ? mealForecastBlockedText : MealForecastFreshness.expiredText
        }
        return hold.waitsForFreshData ? freshDataExpiredText : expiredAbandonText
    }

    /// Instant d'expiration : fin estimée + 10 min (bolus) ou mise en attente + 5 min (données anciennes).
    public static func expiration(of hold: MealDoseHold) -> Date {
        if hold.waitsForMealForecast { return hold.holdStart.addingTimeInterval(mealForecastLifetime) }
        if hold.waitsForFreshData { return hold.holdStart.addingTimeInterval(freshDataLifetime) }
        return hold.estimatedBolusEnd.addingTimeInterval(expirationMinutesAfterEstimatedEnd * secondsPerMinute)
    }

    /// Recalcul : glucides ÷ ratio + correction − insuline active à jour, borné à 0 puis arrondi vers le bas au pas de la pompe.
    /// Rend 0 si une entrée est invalide (ratio ≤ 0, valeur non finie) : rien ne part sans calcul fiable.
    public static func recalculate(carbs: Double, carbRatio: Double, correction: Double, insulinOnBoard: Double) -> Double {
        guard carbs.isFinite, carbRatio.isFinite, carbRatio > 0, correction.isFinite, insulinOnBoard.isFinite else { return 0 }
        return CorrectionPolicy.roundDown(max(0, carbs / carbRatio + correction - max(0, insulinOnBoard)))
    }

    /// Décision à chaque boucle. Ordre de priorité, le premier cas vrai l'emporte :
    /// 1. bolus manuel fait depuis la mise en attente : abandon (même si le bolus d'origine est encore en cours) ;
    /// 2. expiration (maintenant ≥ fin estimée + 10 min, borne incluse) : abandon, même si un bolus est encore lu en cours ;
    /// 3. bolus toujours en cours : attente ;
    /// 4. autre verrou actif : attente, rien ne part (la dose reste en attente jusqu'à l'expiration, qui l'abandonne) ;
    /// 5. dose recalculée nulle (ou invalide) : abandon ;
    /// 6. sinon : proposition de la dose recalculée.
    public static func decide(hold: MealDoseHold, now: Date, bolusInProgress: Bool, manualBolusSinceHold: Bool,
                              recalculatedUnits: Double, indicatedUnits: Double? = nil,
                              otherLocks: [SafetyLock], forecastDate: Date? = nil) -> MealDoseHoldDecision {
        if manualBolusSinceHold { return .abandon(reason: manualBolusAbandonText) }
        if now >= expiration(of: hold) { return .abandon(reason: expiredReason(of: hold, forecastDate: forecastDate)) }
        if hold.waitsForMealForecast,
           !MealForecastFreshness.includesMeal(forecastDate: forecastDate, carbsWrittenAt: hold.carbsWrittenAt) {
            return now >= hold.holdStart.addingTimeInterval(MealForecastFreshness.lifetime)
                ? .abandon(reason: MealForecastFreshness.expiredText) : .wait
        }
        if bolusInProgress { return .wait }
        // Attente de données : un autre verrou n'attend pas, la dose est proposée et la revérification la refuse tout de suite.
        if !otherLocks.isEmpty && !hold.waitsForFreshData { return .wait }
        if hold.unitsIndicated {
            // Dose indiquée : jamais recalculée, elle repart telle quelle ; seule une valeur invalide l'abandonne.
            guard let indicatedUnits, indicatedUnits.isFinite, indicatedUnits > 0 else {
                return .abandon(reason: invalidIndicatedAbandonText)
            }
            return .propose(units: indicatedUnits)
        }
        guard recalculatedUnits.isFinite, recalculatedUnits > 0 else { return .abandon(reason: zeroDoseAbandonText) }
        return .propose(units: recalculatedUnits)
    }

    /// Issue de la confirmation, après le second compte à rebours de 12 s de Gluciprote.
    public enum Confirmation: Equatable, Sendable {
        case send(units: Double)
        /// Dose indiquée : un nouveau bolus est en cours, elle reste en attente (même demande) et sera redemandée.
        case backToWaiting
        case abandon(reason: String)
    }

    /// Dose indiquée : exactement la dose prête (qui est la dose indiquée), jamais réduite ; bolus encore en cours ou
    /// « prête » périmée : retour à l'attente, jamais d'abandon (seuls bolus manuel et expiration abandonnent).
    /// Dose non indiquée : le plus petit de la dose recalculée, de la dose prête et de la dose affichée, comme avant.
    public static func confirm(hold: MealDoseHold, decision: MealDoseHoldDecision, readyUnits: Double,
                               requestedUnits: Double) -> Confirmation {
        if hold.unitsIndicated {
            switch decision {
            case .wait: return .backToWaiting
            case .abandon(let reason): return .abandon(reason: reason)
            case .propose(let units):
                guard units.isFinite, units > 0, abs(requestedUnits - units) < 0.001, abs(readyUnits - units) < 0.001 else {
                    return .abandon(reason: changedIndicatedAbandonText)
                }
                return .send(units: units)
            }
        }
        guard case .propose(let recalculated) = decision else { return .abandon(reason: blockedAgainAbandonText) }
        return .send(units: min(recalculated, readyUnits, requestedUnits))
    }

    /// Une dose « prête » non confirmée dans les 90 s : une dose indiquée est redemandée, les autres sont abandonnées.
    public static func abandonsWhenReadyLapses(_ hold: MealDoseHold) -> Bool { !hold.unitsIndicated }

    // MARK: - Semi-fermée (tâche 10) : retrouver les glucides d'une proposition qui n'en porte pas

    /// Fenêtre de recherche de l'entrée de glucides avant la proposition (min), et tolérance après (s).
    public static let carbLookbackMinutes: Double = 30
    private static let carbLookaheadSeconds: Double = 60

    /// Une proposition de repas (semi-fermée) ne porte que des unités : les glucides sont ceux de l'unique entrée de Loop
    /// datée des 30 min qui précèdent la proposition. Zéro, plusieurs entrées ou valeur invalide : nil, la proposition
    /// n'est alors pas mise en attente (comportement habituel, rien n'est deviné).
    public static func enteredCarbs(proposalDate: Date, meals: [MealRecord]) -> (carbs: Double, date: Date)? {
        let from = proposalDate.addingTimeInterval(-carbLookbackMinutes * secondsPerMinute)
        let to = proposalDate.addingTimeInterval(carbLookaheadSeconds)
        let found = meals.filter { $0.date >= from && $0.date <= to }
        guard found.count == 1, let meal = found.first, meal.carbs.isFinite, meal.carbs > 0 else { return nil }
        return (meal.carbs, meal.date)
    }
}
