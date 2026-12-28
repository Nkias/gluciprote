import Foundation

// V106 (lot Q, Q10) : un seul changement de réglage par fenêtre glissante de 7 jours, sur décision seulement.
// Fonctions pures : rien n'est écrit ici.

/// Proposition du bilan, gardée en liste d'attente jusqu'à la décision.
public struct SettingProposal: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case pending, applied, dismissed
        /// Une proposition plus récente du même réglage a pris sa place.
        case replaced
    }

    public var id: UUID
    public var date: Date
    public var parameter: String
    /// Valeur en service au moment de la proposition.
    public var from: Double
    /// Valeur proposée.
    public var to: Double
    /// Raison en une phrase.
    public var reason: String
    /// Résultat du rejeu sur 14 jours.
    public var replayNote: String
    public var status: Status

    public init(id: UUID = UUID(), date: Date, parameter: String, from: Double, to: Double, reason: String,
                replayNote: String = "", status: Status = .pending) {
        self.id = id
        self.date = date
        self.parameter = parameter
        self.from = from
        self.to = to
        self.reason = reason
        self.replayNote = replayNote
        self.status = status
    }
}

public enum SettingsChangePolicy {
    public static let window: TimeInterval = 7 * 86400

    public enum Refusal: Equatable, Sendable {
        /// Un changement date de moins de 7 jours ; prochain possible à cette date.
        case weeklyLimit(Date)
        /// La valeur en service n'est plus celle de la proposition.
        case obsolete
        /// Réglage inconnu, sécurité ou hors bornes.
        case notAllowed
        /// Fichier des réglages illisible ou non enregistrable : rien n'est modifié.
        case unreadable
        /// Les 7 jours du dernier changement sont passés, mais son bilan du septième jour n'est pas encore rendu.
        case watchInProgress

        public var message: String {
            switch self {
            case .weeklyLimit(let date):
                return "Un réglage a déjà changé cette semaine. Prochain changement possible le \(SettingsChangePolicy.day(date))."
            case .obsolete: return "La valeur en service a changé depuis : rien n'est modifié."
            case .notAllowed: return "Cette valeur n'est pas autorisée : rien n'est modifié."
            case .unreadable: return "Les réglages ne peuvent pas être lus ou enregistrés : rien n'est modifié."
            case .watchInProgress:
                return "Le dernier changement est encore en surveillance : son bilan du septième jour se fait à la "
                    + "prochaine glycémie reçue. Rien n'est modifié."
            }
        }
    }

    /// Première date à laquelle un changement redevient possible ; nil : possible maintenant.
    public static func nextAllowed(changes: [Date], now: Date) -> Date? {
        guard let last = changes.max() else { return nil }
        let next = last.addingTimeInterval(window)
        return now < next ? next : nil
    }

    /// Raison de refuser ce changement ; nil : il peut être appliqué. `changes` : dates des changements déjà
    /// décidés. `watching` : un changement est encore en surveillance.
    public static func refusal(of proposal: SettingProposal, current: AlgorithmSettings, changes: [Date],
                               watching: Bool = false, now: Date) -> Refusal? {
        guard let range = AlgorithmSettings.bounds[proposal.parameter], proposal.to.isFinite, range.contains(proposal.to),
              let value = current.value(of: proposal.parameter) else { return .notAllowed }
        guard abs(value - proposal.from) < 1e-9, abs(proposal.to - value) > 1e-9 else { return .obsolete }
        if let next = nextAllowed(changes: changes, now: now) { return .weeklyLimit(next) }
        return watching ? .watchInProgress : nil
    }

    static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "d MMMM à HH:mm"
        return f.string(from: date)
    }
}
