import Foundation

// Lectures du réservoir de la pompe gardées sur la journée (v98, R5), pour le bilan du jour : `ReservoirCheck.day` a
// besoin de toutes les lectures de la journée, alors que `ReservoirCheckStore` n'en garde que 4 h (contrôle après un
// bolus). Fichiers par jour (`DailyJournal`), une ligne seulement quand la valeur change ou toutes les 30 min.
// Ne sert qu'à informer : rien n'est envoyé à la pompe.

public final class ReservoirDayLog: @unchecked Sendable {
    public static let shared = ReservoirDayLog(directory: GhostJournal.journalURL.deletingLastPathComponent()
        .appendingPathComponent("reservoir", isDirectory: true))

    struct Line: Codable, Equatable {
        var date: Date
        var units: Double
    }

    /// Écart minimal pour noter une nouvelle valeur (U), et délai maximal entre deux lignes.
    static let valueStep = 0.05
    static let maxGap: TimeInterval = 30 * 60

    private let journal: DailyJournal<Line>
    private let lock = NSLock()
    private var last: Line?

    public init(directory: URL, writer: JournalWriter = .shared) {
        journal = DailyJournal<Line>(directory: directory, prefix: "reservoir", retentionDays: 365, dateOf: { $0.date },
                                     writer: writer)
    }

    /// Note une lecture (écriture sur la file des journaux, jamais dans le chemin de la boucle).
    public func record(units: Double, at date: Date, now: Date) {
        guard units.isFinite, units >= 0, date <= now.addingTimeInterval(60) else { return }
        let write: Bool = lock.withLock {
            if let last, abs(last.units - units) < Self.valueStep, date.timeIntervalSince(last.date) < Self.maxGap { return false }
            if let last, date <= last.date { return false }
            last = Line(date: date, units: units)
            return true
        }
        if write { journal.append(Line(date: date, units: units), now: date) }
    }

    /// Lectures de [`from`, `to`], de la plus ancienne à la plus récente.
    public func readings(from: Date, to: Date) -> [ReservoirCheck.Reading] {
        journal.lines(from: from, to: to).sorted { $0.date < $1.date }
            .map { ReservoirCheck.Reading(date: $0.date, units: $0.units) }
    }
}
