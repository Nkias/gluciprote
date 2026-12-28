import CryptoKit
import XCTest
@testable import GlucoprotArchive

/// Données fictives uniquement : aucune clé réelle, aucun relevé.
enum Fixe {
    /// Clé fictive des essais (octets 0 à 31), jamais utilisée par l'application.
    static let cle = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))
    /// Seconde clé fictive (octets 100 à 131).
    static let autreCle = SymmetricKey(data: Data((100..<132).map { UInt8($0) }))
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func evenement(_ n: Int) -> ArchiveEvent {
        ArchiveEvent(id: "fictif-\(n)", date: t0.addingTimeInterval(Double(n) * 60), kind: "message",
                     fields: ["titre": "Essai fictif \(n)", "texte": "Aucune donnée réelle, accents : é è à ç."])
    }

    static func hex(_ text: String) -> Data {
        var data = Data()
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            data.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return data
    }
}

/// Écrit un lot octet par octet d'après la description du format, sans passer par `ArchiveFormat.seal` :
/// la disposition documentée est ainsi vérifiée par une seconde écriture.
enum Fabrique {
    static func entier(_ value: UInt64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

    static func lot(clair: Data, cle: SymmetricKey = Fixe.cle, rang: UInt64 = 1, precedent: Data = Data(count: 32),
                    source: String = "essai", identifiant: Data = Data(repeating: 7, count: 16),
                    creation: UInt64 = 1_800_000_000_000, longueurAnnoncee: UInt64? = nil, version: UInt8 = 1,
                    compression: UInt8 = 1) throws -> Data {
        let comprime = try (clair as NSData).compressed(using: .zlib) as Data
        let nonce = AES.GCM.Nonce()
        var entete = Data("GPAR".utf8)
        entete.append(contentsOf: [version, compression, 0, 0])
        entete += ArchiveFormat.keyID(cle)
        entete += identifiant
        entete += entier(rang)
        entete += precedent
        entete += entier(creation)
        entete += entier(longueurAnnoncee ?? UInt64(clair.count))
        entete += entier(UInt64(comprime.count))
        entete.append(UInt8(source.utf8.count))
        entete += Data(source.utf8)
        entete += Data(nonce)
        let boite = try AES.GCM.seal(comprime, using: cle, nonce: nonce, authenticating: entete)
        return entete + boite.ciphertext + boite.tag
    }
}

/// Source fictive : une liste dont le curseur est le nombre d'événements déjà pris.
final class SourceFictive: ArchiveSource, @unchecked Sendable {
    let id: String
    var events: [ArchiveEvent]
    var coverage: ArchiveCoverage = .complete
    var failure: Error?
    /// Curseurs reçus, dans l'ordre des lectures.
    var cursors: [String?] = []

    init(_ id: String = "essai", count: Int = 3) {
        self.id = id
        events = (0..<count).map(Fixe.evenement)
    }

    func events(after cursor: String?, limit: Int) async throws -> ArchiveBatch {
        cursors.append(cursor)
        if let failure { throw failure }
        let start = min(cursor.flatMap(Int.init) ?? 0, events.count)
        let end = min(start + limit, events.count)
        return ArchiveBatch(events: Array(events[start..<end]), cursor: String(end), coverage: coverage,
                            hasMore: end < events.count)
    }
}

/// Faux Drive : panne de réseau, coupure à mi-parcours avec reprise, contenu abîmé, espace insuffisant.
final class FauxDrive: ArchiveDestination, @unchecked Sendable {
    let id = ArchiveDestinationID.drive
    var files: [String: Data] = [:]
    var partial: [String: Data] = [:]
    var quarantined: [String: Data] = [:]
    var offline = false
    var full = false
    var cutAfter: Int?
    var corruptNext = false
    var uploads = 0
    var bytesSent = 0

    func test() async throws {
        if offline { throw ArchiveError.unreachable("Faux Drive hors ligne.") }
    }

    func find(name: String) async throws -> RemoteLot? {
        if offline { throw ArchiveError.unreachable("Faux Drive hors ligne.") }
        return files[name].map { RemoteLot(identifier: "faux:\(name)", size: $0.count, sha256: ArchiveFormat.hex(ArchiveFormat.sha256($0))) }
    }

    func upload(file: URL, name: String, resume: String?, checkpoint: @Sendable (String) async throws -> Void) async throws {
        if offline { throw ArchiveError.unreachable("Faux Drive hors ligne.") }
        if full { throw ArchiveError.storage("Faux Drive : espace insuffisant.") }
        uploads += 1
        let data = try Data(contentsOf: file)
        var sent = resume.flatMap { _ in partial[name] } ?? Data()
        try await checkpoint("session-\(name)")
        let remaining = data.dropFirst(sent.count)
        if let cut = cutAfter {
            cutAfter = nil
            partial[name] = sent + remaining.prefix(cut)
            bytesSent += cut
            throw ArchiveError.unreachable("Connexion coupée.")
        }
        sent += remaining
        bytesSent += remaining.count
        if corruptNext {
            corruptNext = false
            sent[sent.count - 1] ^= 0xFF
        }
        files[name] = sent
        partial[name] = nil
    }

    func download(name: String) async throws -> Data {
        guard let data = files[name] else { throw ArchiveError.unreachable("Absent.") }
        return data
    }

    func quarantine(name: String) async throws {
        quarantined[name] = files.removeValue(forKey: name)
    }
}

/// Horloge réglable.
final class Horloge: @unchecked Sendable {
    var now = Fixe.t0
}

class ArchiveTestCase: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("gpar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Dossier d'archive de l'iPhone fictif.
    var folder: URL { root.appendingPathComponent("archive", isDirectory: true) }
    var lots: URL { folder.appendingPathComponent("lots", isDirectory: true) }

    func lotFiles(_ url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0.hasSuffix(".gpar") }.sorted()
    }

    /// Écrit dans `dossier` une suite de lots fictifs chaînés, un événement par lot, et renvoie leurs adresses.
    @discardableResult
    func ecrireSuite(_ count: Int, dans dossier: URL, cle: SymmetricKey = Fixe.cle, depuis: Int = 1,
                     precedent: Data = ArchiveFormat.firstDigest) throws -> [URL] {
        try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        var previous = precedent
        var urls: [URL] = []
        for sequence in depuis..<depuis + count {
            let payload = ArchivePayload(source: "essai", cursor: String(sequence), events: [Fixe.evenement(sequence)])
            let id = ArchiveBatchID(Data(repeating: UInt8(sequence), count: 16))
            let sealed = try ArchiveFormat.seal(ArchiveJSON.encoder.encode(payload), key: cle, batchID: id,
                                                sequence: sequence, previousDigest: previous, source: "essai",
                                                createdAt: Fixe.t0.addingTimeInterval(Double(sequence)))
            let url = dossier.appendingPathComponent(ArchiveLot.fileName(sequence: sequence, source: "essai", batchID: id))
            try sealed.write(to: url)
            previous = ArchiveFormat.sha256(sealed)
            urls.append(url)
        }
        return urls
    }
}
