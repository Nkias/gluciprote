import Foundation

// Défaut corrigé : une dose jugée juste après la saisie l'était sur une prévision calculée sans le repas, donc trop
// basse : dose réduite puis refusée. Une dose de repas ne se juge que sur une prévision postérieure à
// l'écriture de ses glucides. Logique pure, aucun envoi ici.

public enum MealForecastFreshness {
    /// Un calcul est demandé dès la saisie ; à défaut, la boucle ordinaire passe toutes les 5 min.
    public static let lifetime: TimeInterval = 6 * 60
    public static let expiredText = "Loop n'a pas recalculé sa prévision avec ce repas en 6 min. Glucides enregistrés ; ouvre l'écran Bolus pour la dose."

    public static func includesMeal(forecastDate: Date?, carbsWrittenAt: Date?) -> Bool {
        guard let forecastDate, let carbsWrittenAt else { return false }
        return forecastDate > carbsWrittenAt
    }
}

/// Reste d'un repas saisi pendant un repas automatique, en attente. Persisté : un redémarrage n'envoie rien, mais le dit.
public struct AwaitedMealRemainder: Codable, Equatable, Sendable {
    public var episodeID: UUID
    public var carbs: Double
    public var carbsWrittenAt: Date
    /// L'attente de la fin d'un bolus a déjà été annoncée.
    public var bolusWaitAnnounced: Bool?
    /// Raison de l'attente après les 12 s, affichée sur la carte et dans le bandeau.
    public var waitReason: String?

    public init(episodeID: UUID, carbs: Double, carbsWrittenAt: Date) {
        self.episodeID = episodeID
        self.carbs = carbs
        self.carbsWrittenAt = carbsWrittenAt
    }
}

/// Sort d'un reste en attente (points 59 et 65). Rien n'est envoyé d'ici ; tous les contrôles sont refaits au jugement.
public enum AwaitedMealRemainderPolicy {
    public enum Decision: Equatable, Sendable {
        /// Délai annulable de 12 s.
        case countdown
        /// Attendre : prévision sans le repas, ou annonce « Je mange » ouverte.
        case wait
        /// Un bolus ou un envoi est en cours : la dose attend sa fin au lieu d'être abandonnée.
        case waitForBolus
        /// Calculer et contrôler la dose maintenant.
        case judge
        /// Épisode clos ou remplacé, mode changé.
        case dropped
        case expired(String)
    }

    /// 12 s depuis la V103 (demande de conception, 20 s avant). Même valeur que `EnteredMealMessages.countdownSeconds`.
    public static let countdown: TimeInterval = 12
    /// Quelle que soit la cause, plus rien ne part d'une saisie de plus de 30 min.
    public static let maximumWait: TimeInterval = 30 * 60
    /// Bolus en cours dont la fin n'est pas connue.
    public static let unknownBolusWait: TimeInterval = 15 * 60
    /// Un envoi que la pompe n'a pas encore confirmé est « en cours » pendant ce délai ; ensuite, il est incertain.
    public static let unconfirmedSendWait: TimeInterval = 5 * 60

    public static let bolusExpiredText = "le bolus en cours ne s'est pas terminé à temps. Glucides enregistrés ; ouvre l'écran Bolus pour la dose."
    public static let tooLateText = "la saisie date de plus de 30 min. Glucides enregistrés ; ouvre l'écran Bolus pour la dose."
    public static let restartText = "l'application a redémarré pendant l'attente, rien n'est parti. Glucides enregistrés ; ouvre l'écran Bolus pour la dose."
    public static let droppedText = "le mode de la boucle ou le repas a changé pendant l'attente, rien n'est parti. Glucides enregistrés ; ouvre l'écran Bolus pour la dose."
    public static let bolusWaitText = "Un bolus est en cours : le reste du repas est recalculé et envoyé à la fin de ce bolus."

    public static func decide(_ awaited: AwaitedMealRemainder, episodeActive: Bool, forecastDate: Date?,
                              announcing: Bool, sendInProgress: Bool, estimatedBolusEnd: Date?, now: Date) -> Decision {
        guard episodeActive else { return .dropped }
        let elapsed = now.timeIntervalSince(awaited.carbsWrittenAt)
        // Horloge reculée de plus d'une minute : dans le doute, rien ne part.
        guard elapsed >= -60 else { return .expired(tooLateText) }
        if elapsed < countdown - 0.5 { return .countdown }
        guard elapsed < maximumWait else { return .expired(tooLateText) }
        if announcing { return .wait }
        if sendInProgress {
            let deadline = estimatedBolusEnd.map { $0.addingTimeInterval(MealDoseHoldPolicy.expirationMinutesAfterEstimatedEnd * 60) }
                ?? awaited.carbsWrittenAt.addingTimeInterval(unknownBolusWait)
            return now < deadline ? .waitForBolus : .expired(bolusExpiredText)
        }
        if MealForecastFreshness.includesMeal(forecastDate: forecastDate, carbsWrittenAt: awaited.carbsWrittenAt) { return .judge }
        return elapsed < MealForecastFreshness.lifetime ? .wait : .expired(MealForecastFreshness.expiredText)
    }

    /// Vraie raison de l'attente, à lire après « Envoi de X U : ». nil : la dose n'attend pas. L'heure n'est donnée que si la fin
    /// du bolus est connue et encore à venir.
    public static func waitReason(_ decision: Decision, announcing: Bool, estimatedBolusEnd: Date?, now: Date,
                                  timeZone: TimeZone) -> String? {
        switch decision {
        case .waitForBolus:
            return "attend la fin du bolus en cours"
                + (estimatedBolusEnd.flatMap { $0 > now ? ", vers \(LoopActions.time($0, timeZone))" : nil } ?? "")
        case .wait where announcing: return "attend la fermeture de l'écran Bolus ou « Je mange »"
        case .wait: return "attend la prévision de Loop qui contient ce repas"
        case .countdown, .judge, .dropped, .expired: return nil
        }
    }

    /// L'utilisateur a lui-même clos ou repris le repas : la fin est déjà annoncée, pas de second message.
    public static func dropsSilently(_ reason: AutoMealDosing.EndReason?) -> Bool {
        switch reason {
        case .userStopped, .userBolus, .mealEntered, .enteredSmaller, .mealRemoved, .remainderSent: return true
        default: return false
        }
    }
}
