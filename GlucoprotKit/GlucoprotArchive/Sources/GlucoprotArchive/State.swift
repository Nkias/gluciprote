import Foundation

/// États d'un lot. `toExport` désigne des événements lus mais pas encore écrits : aucun lot n'est enregistré avant
/// d'avoir été écrit puis relu, cet état ne figure donc jamais dans la file.
public enum ArchiveLotState: String, Codable, Sendable {
    case toExport, localVerified, waitingTransfer, inProgress, verifiedDrive, verifiedMac, archived
}

public struct ArchiveCopy: Codable, Equatable, Sendable {
    public var startedAt: Date?
    public var session: String?
    public var verifiedAt: Date?
    public var remoteIdentifier: String?
    public var attempts = 0
    public var nextAttempt: Date?

    public init() {}
}

/// Une ligne du manifeste : identifiant, rang, dates, taille, empreinte et état des copies. Aucune valeur de santé,
/// aucun contenu, aucune clé.
public struct ArchiveLot: Codable, Equatable, Sendable {
    /// Rang dans l'archive, repris de l'en-tête authentifié du lot.
    public var sequence: Int
    public var batchID: String
    public var source: String
    public var fileName: String
    public var formatVersion: Int
    public var createdAt: Date
    public var periodStart: Date
    public var periodEnd: Date
    public var size: Int
    /// SHA-256 du fichier chiffré, en hexadécimal : c'est aussi l'empreinte que le lot suivant porte dans son en-tête.
    public var sha256: String
    public var keyID: String
    public var drive = ArchiveCopy()
    public var mac = ArchiveCopy()

    public init(sequence: Int, batchID: String, source: String, fileName: String, formatVersion: Int = ArchiveFormat.version,
                createdAt: Date, periodStart: Date, periodEnd: Date, size: Int, sha256: String, keyID: String) {
        self.sequence = sequence
        self.batchID = batchID
        self.source = source
        self.fileName = fileName
        self.formatVersion = formatVersion
        self.createdAt = createdAt
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.size = size
        self.sha256 = sha256
        self.keyID = keyID
    }

    /// Ligne du manifeste d'un lot écrit et relu.
    init(header: ArchiveHeader, sealed: Data, payload: ArchivePayload) {
        // Une suppression vue dans Apple Santé n'a pas de date connue : elle ne compte pas dans la période.
        let dates = payload.events.filter { $0.kind != HealthAnchoredSource.deletionKind }.map(\.date)
        self.init(sequence: header.sequence, batchID: header.batchID.hex, source: header.source,
                  fileName: Self.fileName(sequence: header.sequence, source: header.source, batchID: header.batchID),
                  formatVersion: header.version, createdAt: header.createdAt,
                  periodStart: dates.min() ?? header.createdAt, periodEnd: dates.max() ?? header.createdAt,
                  size: sealed.count, sha256: ArchiveFormat.hex(ArchiveFormat.sha256(sealed)),
                  keyID: ArchiveFormat.hex(header.keyID))
    }

    /// « gp-00000012-alertes-<identifiant>.gpar » : le rang en tête range les fichiers dans l'ordre. Le nom n'est
    /// qu'une commodité, l'ordre qui fait foi est celui des en-têtes authentifiés.
    public static func fileName(sequence: Int, source: String, batchID: ArchiveBatchID) -> String {
        let digits = String(sequence)
        return "gp-" + String(repeating: "0", count: max(0, 8 - digits.count)) + digits + "-\(source)-\(batchID.hex).gpar"
    }

    /// Vrai pour un nom que ce module a pu écrire : aucun séparateur de chemin, aucun fichier caché.
    public static func isValidFileName(_ name: String) -> Bool {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "gp", parts[1].count >= 8, parts[1].allSatisfy({ ("0"..."9").contains($0) }),
              ArchiveFormat.isValidSource(parts[2]), parts[3].hasSuffix(".gpar") else { return false }
        let id = String(parts[3].dropLast(5))
        return id.count == 32 && ArchiveFormat.data(hex: id) != nil
    }

    public func state(enabled: Set<ArchiveDestinationID>) -> ArchiveLotState {
        if drive.verifiedAt != nil, mac.verifiedAt != nil { return .archived }
        if drive.verifiedAt != nil { return .verifiedDrive }
        if mac.verifiedAt != nil { return .verifiedMac }
        if drive.startedAt != nil { return .inProgress }
        return enabled.isEmpty ? .localVerified : .waitingTransfer
    }

    subscript(_ destination: ArchiveDestinationID) -> ArchiveCopy {
        get { destination == .drive ? drive : mac }
        set { if destination == .drive { drive = newValue } else { mac = newValue } }
    }
}

/// File d'attente durable et manifeste. Aucun curseur de source ici : le curseur vit, chiffré, dans le dernier lot
/// de sa source, il avance donc exactement quand le lot est écrit.
struct ArchiveState: Codable, Equatable {
    static let currentVersion = 1
    var version = currentVersion
    var enabled: Set<ArchiveDestinationID> = []
    /// Destinations dont le test a réussi : condition de leur activation.
    var tested: Set<ArchiveDestinationID> = []
    var confirmedKeyID: String?
    var lots: [ArchiveLot] = []
    /// Sources dont la couverture est incomplète, avec la raison (texte de l'application, sans valeur de santé).
    var warnings: [String: String] = [:]
    var lastSuccess: [String: Date] = [:]
    var lastError: [String: String] = [:]
}

enum ArchiveJSON {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}

/// Fichier d'état, réécrit en entier et de manière atomique à chaque changement.
enum ArchiveStateFile {
    static let name = "etat.json"

    /// Fichier absent : état neuf, désactivé. Fichier illisible ou plus récent : erreur, rien n'est réécrit.
    static func load(_ url: URL) throws -> ArchiveState {
        guard FileManager.default.fileExists(atPath: url.path) else { return ArchiveState() }
        let data = try Data(contentsOf: url)
        // Les rangs se suivent de 1 à N et chaque nom est un nom de lot : aucun chemin ne sort du dossier.
        guard let state = try? ArchiveJSON.decoder.decode(ArchiveState.self, from: data),
              state.version == ArchiveState.currentVersion,
              state.lots.enumerated().allSatisfy({ $0.element.sequence == $0.offset + 1 && ArchiveLot.isValidFileName($0.element.fileName) }) else {
            throw ArchiveError.storage("La file d'archivage est illisible : elle est conservée sans modification.")
        }
        return state
    }

    static func save(_ state: ArchiveState, to url: URL) throws {
        try ArchiveFiles.makePrivateFolder(url.deletingLastPathComponent())
        try ArchiveFiles.writeDurably(try ArchiveJSON.encoder.encode(state), to: url)
    }
}

/// Rétention : quatre mois visés dans le cache de l'iPhone. Cette fonction dit seulement si un lot serait
/// purgeable ; AUCUN code de purge n'existe dans cette version. Une purge future ne devra jamais retirer le dernier
/// lot d'une source (il porte son curseur) ni le dernier lot de l'archive (le suivant s'y rattache).
public enum ArchiveRetention {
    public static func eligibleForPurge(_ lot: ArchiveLot, now: Date, restoreProven: Bool,
                                        enabled: Set<ArchiveDestinationID>) -> Bool {
        guard restoreProven, enabled == Set(ArchiveDestinationID.allCases),
              lot.drive.verifiedAt != nil, lot.mac.verifiedAt != nil,
              let limit = Calendar(identifier: .gregorian).date(byAdding: .month, value: -4, to: now) else { return false }
        return lot.createdAt < limit
    }
}
