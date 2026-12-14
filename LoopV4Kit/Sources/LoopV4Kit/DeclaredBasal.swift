import Foundation

// v94 (validée en conception) : en mode PDM, les basales temporaires qu'l'utilisateur valide (« Appliquer » sur
// une proposition « à faire sur le PDM ») ont vraiment lieu dans son corps, mais Loop ne les enregistre pas comme
// insuline délivrée. Elles sont rendues ici sous forme d'écarts au programme, pour les prévisions de Gluciprote.
// Fonction pure : rien n'est écrit dans Loop ni envoyé à la pompe.

/// Basale temporaire déclarée (faite sur le PDM), avec son écart au programme.
public struct DeclaredBasal: Equatable, Sendable {
    public var start: Date
    public var end: Date
    /// Débit posé sur le PDM et débit programmé à ce moment, en U/h.
    public var rate: Double
    public var scheduled: Double

    /// Écart au programme sur la durée (négatif pendant une baisse ou une coupure), en U.
    public var netUnits: Double { (rate - scheduled) * end.timeIntervalSince(start) / 3600 }

    public init(start: Date, end: Date, rate: Double, scheduled: Double) {
        self.start = start
        self.end = end
        self.rate = rate
        self.scheduled = scheduled
    }

    /// Basales déclarées à partir du journal des propositions : seulement les événements `.declared` (pompe
    /// simulée, validés par l'utilisateur). Une nouvelle déclaration remplace la précédente, comme sur le PDM ; une basale
    /// pas encore finie s'arrête à `now` (la suite sera comptée à la boucle suivante). Valeurs incohérentes
    /// (débit négatif ou non fini, durée nulle) : ignorées.
    public static func make(events: [ProposalEvent], since: Date, now: Date) -> [DeclaredBasal] {
        let declared = events
            .filter { $0.kind == .declared && $0.proposal.isDeclaration && $0.date <= now }
            .sorted { $0.date < $1.date }
        var result: [DeclaredBasal] = []
        for (i, event) in declared.enumerated() {
            let p = event.proposal
            guard p.rate.isFinite, p.rate >= 0, p.scheduled.isFinite, p.scheduled >= 0,
                  p.duration.isFinite, p.duration > 0 else { continue }
            var end = event.date.addingTimeInterval(p.duration)
            if i + 1 < declared.count { end = min(end, declared[i + 1].date) }
            end = min(end, now)
            let start = max(event.date, since)
            guard end > start else { continue }
            result.append(DeclaredBasal(start: start, end: end, rate: p.rate, scheduled: p.scheduled))
        }
        return result
    }
}
