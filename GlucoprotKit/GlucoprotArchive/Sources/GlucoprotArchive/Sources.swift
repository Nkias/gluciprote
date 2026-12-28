import CryptoKit
import Foundation

/// Un enregistrement à archiver. Il n'existe en clair qu'en mémoire : sur le disque, il est toujours dans un lot chiffré.
public struct ArchiveEvent: Codable, Equatable, Sendable {
    public var id: String
    public var date: Date
    public var kind: String
    public var fields: [String: String]

    public init(id: String, date: Date, kind: String, fields: [String: String]) {
        self.id = id
        self.date = date
        self.kind = kind
        self.fields = fields
    }
}

public enum ArchiveCoverage: Equatable, Sendable {
    case complete
    case incomplete(String)
}

public struct ArchiveBatch: Sendable {
    public var events: [ArchiveEvent]
    /// Curseur à retenir une fois ces événements écrits de manière sûre. Il est rangé, chiffré, dans le lot lui-même.
    public var cursor: String?
    public var coverage: ArchiveCoverage
    public var hasMore: Bool

    public init(events: [ArchiveEvent], cursor: String?, coverage: ArchiveCoverage = .complete, hasMore: Bool = false) {
        self.events = events
        self.cursor = cursor
        self.coverage = coverage
        self.hasMore = hasMore
    }
}

/// Source en LECTURE SEULE : elle ne modifie et ne supprime jamais rien dans l'application. Elle lève une erreur
/// quand la lecture est impossible : aucun lot n'est alors écrit et le curseur ne bouge pas.
public protocol ArchiveSource: Sendable {
    /// Nom court (minuscules, chiffres et points, 32 caractères au plus), écrit en clair dans l'en-tête des lots :
    /// aucune valeur de santé.
    var id: String { get }
    func events(after cursor: String?, limit: Int) async throws -> ArchiveBatch
}

/// Journal borné que l'application réécrit (messages d'alerte par exemple) : on relit tout et on ne garde que les
/// enregistrements nouveaux ou modifiés. Le curseur est la liste des empreintes déjà archivées encore présentes ;
/// il ne quitte jamais un lot chiffré. Limite : un enregistrement ajouté puis retiré du journal entre deux collectes
/// n'est pas vu.
public struct JournalSource: ArchiveSource {
    public let id: String
    private let read: @Sendable () throws -> [ArchiveEvent]

    public init(id: String, read: @escaping @Sendable () throws -> [ArchiveEvent]) {
        self.id = id
        self.read = read
    }

    private static func fingerprint(_ event: ArchiveEvent) throws -> String {
        ArchiveFormat.hex(ArchiveFormat.sha256(try ArchiveJSON.encoder.encode(event)).prefix(12))
    }

    public func events(after cursor: String?, limit: Int) async throws -> ArchiveBatch {
        let records = try read().sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        let known = Set((cursor ?? "").split(separator: " ").map(String.init))
        var kept: [String] = [], fresh: [ArchiveEvent] = []
        var more = false
        for record in records {
            let print = try Self.fingerprint(record)
            if known.contains(print) {
                kept.append(print)
            } else if fresh.count < limit {
                fresh.append(record)
                kept.append(print)
            } else {
                more = true
            }
        }
        return ArchiveBatch(events: fresh, cursor: kept.joined(separator: " "), hasMore: more)
    }
}

public struct HealthChanges: Sendable {
    public var added: [ArchiveEvent]
    public var deletedIDs: [String]
    public var anchor: Data
    public var hasMore: Bool
    public var incompleteReason: String?

    public init(added: [ArchiveEvent], deletedIDs: [String], anchor: Data, hasMore: Bool, incompleteReason: String? = nil) {
        self.added = added
        self.deletedIDs = deletedIDs
        self.anchor = anchor
        self.hasMore = hasMore
        self.incompleteReason = incompleteReason
    }
}

/// Lecture ancrée d'un type Apple Santé (`HKAnchoredObjectQuery`). L'adaptateur HealthKit reste à écrire :
/// seul un faux lecteur existe dans les essais. Rien n'est jamais modifié ni purgé dans Apple Santé.
public protocol HealthAnchoredReader: Sendable {
    func changes(anchor: Data?, limit: Int) async throws -> HealthChanges
}

/// L'ancre rendue par Apple Santé devient le curseur du lot : elle n'avance donc qu'avec l'écriture durable du lot.
/// Si la lecture échoue (iPhone verrouillé, autorisation retirée), l'erreur remonte et l'ancre précédente reste.
public struct HealthAnchoredSource: ArchiveSource {
    public static let deletionKind = "suppression"

    public let id: String
    private let reader: HealthAnchoredReader

    public init(id: String, reader: HealthAnchoredReader) {
        self.id = id
        self.reader = reader
    }

    public func events(after cursor: String?, limit: Int) async throws -> ArchiveBatch {
        let changes = try await reader.changes(anchor: cursor.flatMap { Data(base64Encoded: $0) }, limit: limit)
        // Une suppression est archivée comme un événement : elle n'efface rien des lots précédents. Sa date est
        // inconnue d'Apple Santé, fixée à 1970.
        let deleted = changes.deletedIDs.map {
            ArchiveEvent(id: $0, date: Date(timeIntervalSince1970: 0), kind: Self.deletionKind, fields: [:])
        }
        return ArchiveBatch(events: changes.added + deleted, cursor: changes.anchor.base64EncodedString(),
                            coverage: changes.incompleteReason.map { .incomplete($0) } ?? .complete, hasMore: changes.hasMore)
    }
}
