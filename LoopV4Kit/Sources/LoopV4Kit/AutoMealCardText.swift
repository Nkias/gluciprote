import Foundation

/// Repas saisi pendant un repas automatique (L3-T6) : ce que la carte doit dire en plus de la première part.
public struct AutoMealEntry: Equatable, Sendable {
    /// État de l'envoi du reste.
    public enum Remainder: Equatable, Sendable {
        /// Délai annulable de 20 s en cours ; `seconds` : secondes restantes si connues.
        case waiting(units: Double, seconds: Int?)
        case sending(units: Double)
        case sent(units: Double)
        /// Peut-être parti : ne rien refaire avant d'avoir vérifié la pompe.
        case uncertain(units: Double)
        case refused(reason: String)
        /// Aucun reste à envoyer.
        case none
    }
    /// Part automatique envoyée avant la saisie.
    public var firstPartUnits: Double
    /// Total envoyé (première part comprise) et dose prévue pour le repas saisi.
    public var sentUnits: Double
    public var plannedUnits: Double
    public var remainder: Remainder
    /// Part de `sentUnits` admise mais pas encore confirmée par la pompe (comptée pour l'insuline active, affichée à part).
    public var pendingUnits: Double

    public init(firstPartUnits: Double, sentUnits: Double, plannedUnits: Double, remainder: Remainder,
                pendingUnits: Double = 0) {
        self.pendingUnits = pendingUnits.isFinite ? max(0, pendingUnits) : 0
        self.firstPartUnits = firstPartUnits
        self.sentUnits = sentUnits
        self.plannedUnits = plannedUnits
        self.remainder = remainder
    }
}

/// Textes de la carte du repas automatique (fonctions pures).
public enum AutoMealCardText {
    public static func title(_ entry: AutoMealEntry) -> String {
        let planned = LoopActions.number(entry.plannedUnits)
        let pending = min(entry.pendingUnits, max(0, entry.sentUnits))
        guard pending > 0 else { return "Repas saisi : \(LoopActions.number(entry.sentUnits)) U envoyés sur \(planned) U" }
        let pendingText = "\(LoopActions.number(pending)) U en cours d'envoi"
        let confirmed = entry.sentUnits - pending
        if confirmed <= 0.0001 { return "Repas saisi : \(pendingText) sur \(planned) U" }
        return "Repas saisi : \(LoopActions.number(confirmed)) U envoyés et \(pendingText) sur \(planned) U"
    }

    public static func firstPart(_ entry: AutoMealEntry) -> String {
        "Part automatique avant la saisie : \(LoopActions.number(entry.firstPartUnits)) U"
    }

    public static func status(_ remainder: AutoMealEntry.Remainder) -> String? {
        switch remainder {
        case .waiting(let units, let seconds):
            return "Envoi de \(LoopActions.number(units)) U" + (seconds.map { " dans \($0) s" } ?? " après le délai annulable")
        case .sending(let units): return "Envoi de \(LoopActions.number(units)) U en cours"
        case .sent(let units): return "Reste de \(LoopActions.number(units)) U envoyé"
        case .uncertain(let units):
            return "Reste de \(LoopActions.number(units)) U : envoi non confirmé, vérifier la pompe avant de recommencer"
        case .refused(let reason):
            let cause = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return "Reste refusé" + (cause.isEmpty ? "" : " : " + cause) + ". Rien n'est parti"
        case .none: return nil
        }
    }

    /// Le bouton « Envoyer le reste » reste inactif tant qu'un envoi est en attente ou en cours.
    public static func canSendRemainder(_ remainder: AutoMealEntry.Remainder) -> Bool {
        switch remainder {
        case .waiting, .sending, .uncertain: return false
        case .sent, .refused, .none: return true
        }
    }
}
