import Foundation

// (V104) Duo, carré ou repas en deux parts, prévision sous 70 mg/dL. Décision de conception : « on prévient l'utilisateur,
// on lui demande sa validation avec Face ID ou code du téléphone. Si ok, on envoie. Sinon, on annule. » Depuis tous les écrans.
// Textes et bornes de la demande, fonctions pures. Rien n'est envoyé d'ici.

public struct SplitValidation: Equatable, Sendable {
    /// Même durée que les autres doses à confirmer.
    public static let lifetime = UserDoseGate.confirmationHold
    /// Écran Bolus d'un repas : temps laissé pour enregistrer ses glucides avant de poser la question sans eux.
    public static let mealWait: TimeInterval = 3 * 60
    static let mealExpectedText = "Glycémie prévue sous 70 mg/dL sans ce repas : enregistre ses glucides, Loop jugera ce bolus avec eux."
    static let recalculatingText = "Glucides enregistrés : Loop recalcule sa prévision avec ce repas."

    public let planID: UUID
    public let kind: SplitBolusKind
    public let askedAt: Date
    /// Glycémie minimale prévue, bolus compris.
    public let forecast: Double
    /// Les glucides du repas sont aussi dans la prévision. Faux : lancé depuis un écran Bolus.
    public let includesMeal: Bool
    /// Unités qui partent dès l'accord, envois en retard regroupés : augmente si la réponse tarde.
    public let nextUnits: Double
    public let includesLate: Bool
    public let remaining: Double
    public let sent: Double
    /// Passé cette heure, le reste est annulé. Jamais après la borne de rattrapage du plan : un accord y serait sans effet.
    public let deadline: Date

    public func isSameRequest(as other: SplitValidation) -> Bool { planID == other.planID && askedAt == other.askedAt }
    /// L'accord donné ici vaut encore : même demande, et rien de plus à envoyer d'un coup que ce qui était affiché.
    public func covers(_ current: SplitValidation) -> Bool {
        isSameRequest(as: current) && current.nextUnits <= nextUnits + SplitBolusPlan.pumpStepUnits / 2
    }

    private func units(_ value: Double) -> String { LoopActions.number(value) + " U" }
    /// Arrondie vers le bas : « 70 » ne s'affiche jamais pour une prévision sous 70.
    public var forecastText: String { forecast < 40 ? "sous 40 mg/dL" : "à \(Int(forecast.rounded(.down))) mg/dL" }

    public var title: String { "\(kind.titleLabel) à valider" }
    public func message(timeZone: TimeZone = .current) -> String {
        let later = remaining - nextUnits
        return (includesMeal ? "Avec ce repas et ce bolus, ta glycémie est prévue \(forecastText) au plus bas."
                             : "Avec ce bolus, ta glycémie est prévue \(forecastText) au plus bas. Seuls les glucides déjà enregistrés sont comptés.")
            + "\n\n"
            + "Si tu valides : \(units(nextUnits)) tout de suite" + (includesLate ? " (envois en retard compris)" : "")
            + (later > 0.001 ? ", puis \(units(later)) comme prévu." : ".")
            + (sent > 0.001 ? " Déjà envoyé : \(units(sent))." : "")
            + "\n\nSans réponse à \(LoopActions.time(deadline, timeZone)), \(sent > 0.001 ? "le reste" : "le bolus") est annulé."
    }
    public static let acceptLabel = "Envoyer (Face ID ou code)"
    public var refuseLabel: String { sent > 0.001 ? "Annuler le reste" : "Annuler le bolus" }
    public var authReason: String { "\(kind.titleLabel) : envoyer \(units(remaining)) malgré une glycémie prévue \(forecastText)" }

    /// Ligne du journal et de la carte pendant l'attente.
    public var waitingText: String {
        "Glycémie prévue \(forecastText)\(includesMeal ? " malgré ce repas" : "") : ta validation est demandée, rien ne part sans elle."
    }
    /// Reste annulé, avec son motif. Ce qui est déjà parti est dit.
    public func cancelledText(why: String) -> String {
        (sent > 0.001 ? "\(units(sent)) envoyées, \(units(remaining)) annulées" : "Aucune insuline envoyée, \(units(remaining)) annulées")
            + " : \(why). " + (includesMeal ? "Glucides enregistrés dans Loop ; ouvre" : "Ouvre") + " l'écran Bolus si tu veux une dose."
    }
}

extension SplitBolusRecord {
    /// Demande en cours, avec la dose qui partirait à cet instant. nil : aucune, ou plan terminé.
    public func pendingValidation(now: Date) -> SplitValidation? {
        guard isActive, let asked = validationAskedAt, let forecast = validationForecast,
              let next = plan.sends.first(where: { $0.status == .pending }) else { return nil }
        var deadline = asked.addingTimeInterval(SplitValidation.lifetime)
        if let bound = plan.catchUpDeadline { deadline = min(deadline, bound) }
        // Repas en deux parts, rien n'est parti : à l'heure de la seconde part, la première est en retard et tout est annulé.
        if cancelsIfFirstUnsent == true, let first = plan.sends.first, !plan.sends.contains(where: { $0.status == .sent }) {
            deadline = min(deadline, first.date.addingTimeInterval(Double(plan.intervalMinutes) * 60))
        }
        let due = plan.unitsDue(now: min(max(now, asked), deadline))
        return SplitValidation(planID: id, kind: plan.kind, askedAt: asked, forecast: forecast,
                               includesMeal: includesMeal == true, nextUnits: due,
                               includesLate: due - next.units > 0.001, remaining: plan.remainingPlannedUnits,
                               sent: plan.sentUnits, deadline: deadline)
    }

    /// Glucides de ce repas pas encore enregistrés, et toujours attendus.
    func awaitsMeal(now: Date) -> Bool { mealExpectedUntil.map { now < $0 } ?? false }

    /// Première prévision avec des glucides enregistrés après le lancement : l'accord donné sans eux ne descend plus sous elle. À 70 ou
    /// plus, il n'a plus d'objet. Faux : rien n'a changé.
    mutating func countRecordedMeal(forecast: Double?, forecastDate: Date?) -> Bool {
        guard let forecast, forecast.isFinite,
              MealForecastFreshness.includesMeal(forecastDate: forecastDate, carbsWrittenAt: mealRecordedAt) else { return false }
        mealRecordedAt = nil
        if let accepted = acceptedForecast {
            acceptedForecast = forecast >= SplitBolusPlan.forecastFloorMgdl ? nil : max(accepted, forecast)
        }
        return true
    }

    /// Pose la demande. Faux, rien ne part : les glucides du repas sont attendus, ou la prévision date d'avant leur enregistrement ou
    /// d'avant le lancement ; la suivante est attendue (5 min au plus : ensuite, règle ordinaire d'une prévision périmée).
    mutating func askValidation(forecast: Double, forecastDate: Date?, now: Date) -> Bool {
        if awaitsMeal(now: now) {
            note = SplitValidation.mealExpectedText
            return false
        }
        if mealRecordedAt != nil, !MealForecastFreshness.includesMeal(forecastDate: forecastDate, carbsWrittenAt: mealRecordedAt) {
            note = SplitValidation.recalculatingText
            return false
        }
        guard let forecastDate, let start = plan.sends.first?.date, forecastDate >= start else {
            note = "Glycémie prévue sous 70 mg/dL avant ce bolus : Loop recalcule sa prévision avec lui."
            return false
        }
        validationAskedAt = now
        validationForecast = forecast
        note = pendingValidation(now: now)?.waitingText ?? "Prévision basse : ta validation est demandée."
        return true
    }

    mutating func clearValidation() {
        validationAskedAt = nil
        validationForecast = nil
    }
}
