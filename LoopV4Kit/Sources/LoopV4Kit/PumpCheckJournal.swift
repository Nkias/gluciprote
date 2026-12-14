import Foundation

// Journal de la vérification de la pompe : écarts trouvés, état de l'observation, notifications dues.
// Fichier illisible : mis de côté, jamais écrasé (même règle que `DebriefStore`).

public struct PumpCheckEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case observed, corrected, awaitingConfirmation, confirmed, declined, undone
    }

    public var discrepancy: PumpCheckDiscrepancy
    public var detectedAt: Date
    public var action: PumpCheckAction
    public var status: Status
    public var noticeText: String
    public var deliverAt: Date
    public var notifiedAt: Date?
    public var confirmedAt: Date?
    public var appliedAt: Date?
    public var undoneAt: Date?
    public var correctionIDs: [String]

    /// Identifiant de l'écart : un écart revu à la lecture suivante n'est jamais compté deux fois.
    public var id: String { discrepancy.id }

    public init(discrepancy: PumpCheckDiscrepancy, detectedAt: Date, action: PumpCheckAction, status: Status,
                noticeText: String, deliverAt: Date, notifiedAt: Date? = nil, confirmedAt: Date? = nil,
                appliedAt: Date? = nil, undoneAt: Date? = nil, correctionIDs: [String] = []) {
        self.discrepancy = discrepancy
        self.detectedAt = detectedAt
        self.action = action
        self.status = status
        self.noticeText = noticeText
        self.deliverAt = deliverAt
        self.notifiedAt = notifiedAt
        self.confirmedAt = confirmedAt
        self.appliedAt = appliedAt
        self.undoneAt = undoneAt
        self.correctionIDs = correctionIDs
    }
}

public final class PumpCheckJournal: @unchecked Sendable {
    public static let retentionDays = 365.0

    public static var defaultURL: URL {
        GhostJournal.journalURL.deletingLastPathComponent().appendingPathComponent("pump-check.json")
    }

    public static let shared = PumpCheckJournal(fileURL: PumpCheckJournal.defaultURL)

    private struct State: Codable {
        var startedAt: Date?
        var matchedPatches: Set<Int> = []
        var lastSuccessfulCheck: Date?
        var entries: [PumpCheckEntry] = []
    }

    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public var startedAt: Date? { read().startedAt }
    public var matchedPatches: Set<Int> { read().matchedPatches }
    public var lastSuccessfulCheck: Date? { read().lastSuccessfulCheck }
    public var entries: [PumpCheckEntry] { read().entries }

    /// Pose `startedAt` une seule fois, ajoute les patchs concordés, note la lecture réussie.
    public func noteRead(_ result: PumpCheckResult, now: Date) {
        mutate { state in
            if state.startedAt == nil { state.startedAt = now }
            state.matchedPatches.formUnion(result.matchedPatches)
            state.lastSuccessfulCheck = now
            Self.purge(&state, reference: now)
        }
    }

    /// Ajoute les écarts nouveaux (par identifiant) et rend seulement ceux-là.
    @discardableResult
    public func add(_ newEntries: [PumpCheckEntry]) -> [PumpCheckEntry] {
        var added: [PumpCheckEntry] = []
        mutate { state in
            var known = Set(state.entries.map(\.id))
            for entry in newEntries where known.insert(entry.id).inserted {
                state.entries.append(entry)
                added.append(entry)
            }
            if let reference = newEntries.map(\.detectedAt).max() { Self.purge(&state, reference: reference) }
        }
        return added
    }

    public func update(id: String, _ change: (inout PumpCheckEntry) -> Void) {
        mutate { state in
            guard let index = state.entries.firstIndex(where: { $0.id == id }) else { return }
            change(&state.entries[index])
        }
    }

    /// Notifications à envoyer : heure de livraison passée, pas encore notifiées.
    public func dueNotices(now: Date) -> [PumpCheckEntry] {
        entries.filter { $0.notifiedAt == nil && $0.deliverAt <= now }.sorted { $0.deliverAt < $1.deliverAt }
    }

    /// Corrections confirmées par l'utilisateur dont l'heure d'application (6 h la nuit) est passée.
    public func dueCorrections(now: Date, timeZone: TimeZone = .current) -> [PumpCheckEntry] {
        entries.filter { entry in
            guard entry.status == .confirmed, entry.appliedAt == nil, let confirmedAt = entry.confirmedAt else { return false }
            return PumpCheckPolicy.applyAt(confirmedAt: confirmedAt, timeZone: timeZone) <= now
        }
    }

    /// « Revenir en observation » : une nouvelle semaine.
    public func restartObservation(now: Date) {
        mutate { $0.startedAt = now }
    }

    // MARK: - Fichier

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    private static func purge(_ state: inout State, reference: Date) {
        let limit = reference.addingTimeInterval(-retentionDays * 86_400)
        state.entries.removeAll { $0.detectedAt < limit }
    }

    private func read() -> State {
        lock.withLock {
            guard let data = try? Data(contentsOf: fileURL) else { return State() }
            return (try? Self.decoder().decode(State.self, from: data)) ?? State()
        }
    }

    private func mutate(_ change: (inout State) -> Void) {
        lock.withLock {
            var state = State()
            if let data = try? Data(contentsOf: fileURL) {
                if let decoded = try? Self.decoder().decode(State.self, from: data) {
                    state = decoded
                } else {
                    // Illisible : mis de côté, jamais écrasé sans copie. Copie impossible : on n'écrit rien.
                    let stamp = SafeNumbers.int(Date().timeIntervalSince1970).map(String.init) ?? UUID().uuidString
                    let aside = fileURL.deletingPathExtension().appendingPathExtension("illisible-\(stamp).json")
                    guard (try? data.write(to: aside, options: .withoutOverwriting)) != nil else { return }
                }
            }
            change(&state)
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Self.encoder().encode(state).write(to: fileURL, options: .atomic)
        }
    }
}
