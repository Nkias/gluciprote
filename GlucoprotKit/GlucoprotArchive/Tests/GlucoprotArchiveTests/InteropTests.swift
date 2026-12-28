import CryptoKit
import XCTest
@testable import GlucoprotArchive

/// Concordance avec le lecteur indépendant Python. Clé et contenu fictifs.
final class InteropTests: ArchiveTestCase {
    /// Lot écrit par `gluciprote/archive/tests/fabriquer_lot_fictif.py` (Python, bibliothèque « cryptography », zlib en
    /// deflate brut), avec la clé fictive des essais : `sceller(contenu(1), rang=1)`.
    private static let pythonLot = "R1BBUgEBAAAL0U7IpP4Z1cR09DA2D0y2AQEBAQEBAQEBAQEBAQEBAQAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAGjGFxQAAAAAAAAAADtAAAAAAAAALQFZXNzYWmDe4mR396UyK/pKsO0lLON+mvvr0FdvL6+0352xrgcL5xur6NZThTWPNMSjv18IDcyR2XYdtkQu/HYs7L98YTq7D1zgeV2hQZs9Ce+p5gky9ekXHEUTqy13mUCr02YCwKMYOJBPfpjzMFKrHJJw1SPRjAbPeKoQIJ1deCrTqdIPYOPWXT2t9daDNFWSj+3c9ml3U7DLL8KGXK8F2v585mIigsc/BXzS4kNByFQJ+jJf3iG8y1nWrkXsJBORth8mjmqNGKEDgkY70xtvNq0h6tw"

    func testSwiftReadsTheLotWrittenByPython() throws {
        let sealed = try XCTUnwrap(Data(base64Encoded: Self.pythonLot))
        let header = try ArchiveFormat.header(of: sealed)
        XCTAssertEqual(header.keyID, ArchiveFormat.keyID(Fixe.cle))
        XCTAssertEqual(header.sequence, 1)
        XCTAssertEqual(header.previousDigest, ArchiveFormat.firstDigest)
        XCTAssertEqual(header.source, "essai")
        XCTAssertEqual(header.batchID, ArchiveBatchID(Data(repeating: 1, count: 16)))
        XCTAssertEqual(header.createdAt, Fixe.t0)
        let payload = try ArchivePayload.decode(ArchiveFormat.open(sealed, key: Fixe.cle))
        XCTAssertEqual(payload.cursor, "curseur-1")
        XCTAssertEqual(payload.events.map(\.id), ["fictif-python-1-0"])
        XCTAssertEqual(payload.events[0].fields["texte"], "Aucune donnée réelle, accents : é è à ç.")
        XCTAssertThrowsError(try ArchiveFormat.open(sealed, key: Fixe.autreCle)) {
            XCTAssertEqual($0 as? ArchiveError, .wrongKey)
        }
    }

    /// Essai réel dans les deux sens, lancé par `gluciprote/archive/essai-interop.sh` : Python a écrit une suite de lots
    /// dans `python/`, Swift la contrôle et la relit, puis écrit la sienne dans `swift/` pour le lecteur Python.
    func testLiveExchangeWithPython() throws {
        guard let path = ProcessInfo.processInfo.environment["GPAR_INTEROP_DIR"] else {
            throw XCTSkip("Lancé seulement par gluciprote/archive/essai-interop.sh")
        }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let keys = MemoryKeyStore()
        try keys.add(Fixe.cle)

        let python = dir.appendingPathComponent("python", isDirectory: true)
        let report = ArchiveChain.verify(folder: python, keys: keys)
        XCTAssertTrue(report.isIntact, "\(report.problems)")
        XCTAssertEqual([report.lots, report.authenticated, report.intactThrough], [4, 4, 4])
        let relu = try ArchiveChain.restore(folder: python, keys: keys)
        for (index, payload) in relu.enumerated() {
            let attendu = try Data(contentsOf: python.appendingPathComponent("attendu-\(index + 1).json"))
            XCTAssertEqual(payload, try ArchivePayload.decode(attendu), "lot \(index + 1)")
        }
        XCTAssertEqual(relu.map(\.events.count), [1, 200, 1, 1])

        let swift = dir.appendingPathComponent("swift", isDirectory: true)
        try FileManager.default.createDirectory(at: swift, withIntermediateDirectories: true)
        var previous = ArchiveFormat.firstDigest
        for (index, count) in [1, 200, 3].enumerated() {
            let sequence = index + 1
            let payload = ArchivePayload(source: "essai", cursor: "curseur-\(sequence)",
                                         events: (0..<count).map { Fixe.evenement(sequence * 1_000 + $0) })
            let plain = try ArchiveJSON.encoder.encode(payload)
            let id = ArchiveBatchID(Data(repeating: UInt8(sequence), count: 16))
            let sealed = try ArchiveFormat.seal(plain, key: Fixe.cle, batchID: id, sequence: sequence, previousDigest: previous,
                                                source: "essai", createdAt: Fixe.t0)
            try sealed.write(to: swift.appendingPathComponent(ArchiveLot.fileName(sequence: sequence, source: "essai", batchID: id)))
            try plain.write(to: swift.appendingPathComponent("attendu-\(sequence).json"))
            previous = ArchiveFormat.sha256(sealed)
        }
        try Data((RecoveryCode.encode(Fixe.cle) + "\n").utf8).write(to: dir.appendingPathComponent("code-fictif.txt"))
    }
}
