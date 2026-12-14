import Foundation

// Point 18 : pas de double envoi du reste. Porte pure : tant qu'un envoi est en cours, toute autre demande est refusée
// (le bouton se désactive au premier geste). Un envoi resté sans réponse libère la porte après `timeout` (horloge
// monotone passée par l'appelant), comme `AutoSendReservation`.

public struct RemainderGate: Equatable, Sendable {
    public static let timeout: TimeInterval = AutoSendReservation.timeout
    private var since: TimeInterval?

    public init() {}

    public func isBusy(uptime: TimeInterval) -> Bool {
        guard let since else { return false }
        return uptime >= since && uptime - since < Self.timeout
    }

    /// Vrai : la demande peut partir (la porte est prise). Faux : un envoi est déjà en cours.
    public mutating func begin(uptime: TimeInterval) -> Bool {
        guard !isBusy(uptime: uptime) else { return false }
        since = uptime
        return true
    }

    public mutating func finish() { since = nil }
}
