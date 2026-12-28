import CryptoKit
import XCTest
@testable import GlucoprotArchive

/// Une archive se relit et se contrôle : intégrité de chaque lot, ordre, absence de trou. Données fictives.
final class ChainTests: ArchiveTestCase {
    private var dossier: URL { root.appendingPathComponent("suite", isDirectory: true) }

    private func cles(_ keys: SymmetricKey...) throws -> MemoryKeyStore {
        let store = MemoryKeyStore()
        for key in keys { try store.add(key) }
        return store
    }

    private func identifiants(_ payloads: [ArchivePayload]) -> [String] { payloads.flatMap(\.events).map(\.id) }

    func testIntactArchiveIsVerifiedAndReadBackInOrder() throws {
        try ecrireSuite(5, dans: dossier)
        let sansCle = ArchiveChain.verify(folder: dossier)
        XCTAssertTrue(sansCle.isIntact, "\(sansCle.problems)")
        XCTAssertEqual([sansCle.lots, sansCle.intactThrough, sansCle.authenticated], [5, 5, 0])
        let avecCle = ArchiveChain.verify(folder: dossier, keys: try cles(Fixe.cle))
        XCTAssertTrue(avecCle.isIntact, "\(avecCle.problems)")
        XCTAssertEqual([avecCle.lots, avecCle.intactThrough, avecCle.authenticated, avecCle.events, avecCle.withoutKey], [5, 5, 5, 5, 0])
        let relu = try ArchiveChain.restore(folder: dossier, keys: try cles(Fixe.cle))
        XCTAssertEqual(identifiants(relu), (1...5).map { "fictif-\($0)" })
        XCTAssertEqual(relu.map(\.cursor), (1...5).map { String($0) })
    }

    /// L'ordre vient de l'en-tête authentifié : renommer les fichiers ne change ni le contrôle ni la relecture.
    func testOrderComesFromTheAuthenticatedHeaderNotFromFileNames() throws {
        let urls = try ecrireSuite(4, dans: dossier)
        for (index, url) in urls.enumerated() {
            try FileManager.default.moveItem(at: url, to: dossier.appendingPathComponent("gp-\(9 - index)-melange.gpar"))
        }
        XCTAssertTrue(ArchiveChain.verify(folder: dossier).isIntact)
        XCTAssertEqual(identifiants(try ArchiveChain.restore(folder: dossier, keys: try cles(Fixe.cle))),
                       (1...4).map { "fictif-\($0)" })
    }

    func testMissingLotIsAGap() throws {
        let urls = try ecrireSuite(5, dans: dossier)
        try FileManager.default.removeItem(at: urls[2])
        let report = ArchiveChain.verify(folder: dossier)
        XCTAssertFalse(report.isIntact)
        XCTAssertEqual(report.intactThrough, 2)
        XCTAssertTrue(report.problems.contains { $0.contains("rang 3 manque") }, "\(report.problems)")
        XCTAssertThrowsError(try ArchiveChain.restore(folder: dossier, keys: try cles(Fixe.cle)))
    }

    func testSeveralMissingLotsAreNamed() throws {
        let urls = try ecrireSuite(6, dans: dossier)
        for url in urls[1...3] { try FileManager.default.removeItem(at: url) }
        let report = ArchiveChain.verify(folder: dossier)
        XCTAssertEqual(report.intactThrough, 1)
        XCTAssertTrue(report.problems.contains { $0.contains("rang 2 à 4 manquent") }, "\(report.problems)")
    }

    func testArchiveMustStartAtTheFirstLot() throws {
        try ecrireSuite(2, dans: dossier, depuis: 3, precedent: ArchiveFormat.sha256(Data("lot 2 fictif".utf8)))
        let report = ArchiveChain.verify(folder: dossier)
        XCTAssertEqual(report.intactThrough, 0)
        XCTAssertTrue(report.problems.contains { $0.contains("rang 1 à 2 manquent") }, "\(report.problems)")
    }

    /// La perte des derniers lots ne se voit pas dans les fichiers : elle se voit contre le manifeste.
    func testLossOfTheLastLotsIsSeenAgainstTheManifest() throws {
        let urls = try ecrireSuite(5, dans: dossier)
        let manifeste = try urls.map { url -> ArchiveLot in
            let data = try Data(contentsOf: url)
            let payload = try ArchivePayload.decode(ArchiveFormat.open(data, key: Fixe.cle))
            return ArchiveLot(header: try ArchiveFormat.header(of: data), sealed: data, payload: payload)
        }
        XCTAssertTrue(ArchiveChain.verify(folder: dossier, expected: manifeste).isIntact)
        try FileManager.default.removeItem(at: urls[4])
        try FileManager.default.removeItem(at: urls[3])
        XCTAssertTrue(ArchiveChain.verify(folder: dossier).isIntact, "sans manifeste, la fin perdue ne se voit pas")
        let report = ArchiveChain.verify(folder: dossier, expected: manifeste)
        XCTAssertFalse(report.isIntact)
        XCTAssertEqual(report.intactThrough, 3)
        XCTAssertTrue(report.problems.contains { $0.contains("rang 4 à 5") }, "\(report.problems)")
        XCTAssertThrowsError(try ArchiveChain.restore(folder: dossier, keys: try cles(Fixe.cle), expected: manifeste))
    }

    func testCorruptedLotIsRefusedWithAndWithoutTheKey() throws {
        let urls = try ecrireSuite(4, dans: dossier)
        var data = try Data(contentsOf: urls[1])
        data[data.count - 20] ^= 0x01 // un bit du texte chiffré du lot 2
        try data.write(to: urls[1])
        // Sans clé : le lot 3 ne reconnaît plus l'empreinte du lot 2.
        let sansCle = ArchiveChain.verify(folder: dossier)
        XCTAssertEqual(sansCle.intactThrough, 2, "le lot 2 abîmé ne se voit qu'au lot 3 quand la clé manque")
        XCTAssertTrue(sansCle.problems.contains { $0.contains("rang 3 ne suit pas") }, "\(sansCle.problems)")
        // Avec la clé : le lot 2 lui-même échoue au contrôle d'authenticité.
        let avecCle = ArchiveChain.verify(folder: dossier, keys: try cles(Fixe.cle))
        XCTAssertEqual(avecCle.intactThrough, 1)
        XCTAssertTrue(avecCle.problems.contains { $0.contains("rang 2") && $0.contains("authenticité") }, "\(avecCle.problems)")
        XCTAssertThrowsError(try ArchiveChain.restore(folder: dossier, keys: try cles(Fixe.cle))) {
            guard case ArchiveError.verification = $0 else { return XCTFail("\($0)") }
        }
    }

    /// Le dernier lot n'a pas de suivant : abîmé, il se voit avec la clé ou avec le manifeste.
    func testCorruptedLastLotNeedsTheKeyOrTheManifest() throws {
        let urls = try ecrireSuite(3, dans: dossier)
        let original = try Data(contentsOf: urls[2])
        let payload = try ArchivePayload.decode(ArchiveFormat.open(original, key: Fixe.cle))
        let ligne = ArchiveLot(header: try ArchiveFormat.header(of: original), sealed: original, payload: payload)
        var data = original
        data[data.count - 1] ^= 0x80
        try data.write(to: urls[2])
        XCTAssertFalse(ArchiveChain.verify(folder: dossier, keys: try cles(Fixe.cle)).isIntact)
        let contreManifeste = ArchiveChain.verify(folder: dossier, expected: [ligne])
        XCTAssertTrue(contreManifeste.problems.contains { $0.contains("rang 3 diffère du manifeste") }, "\(contreManifeste.problems)")
    }

    func testTruncatedLotIsRefused() throws {
        let urls = try ecrireSuite(5, dans: dossier)
        let data = try Data(contentsOf: urls[3])
        try data.prefix(data.count - 7).write(to: urls[3])
        let report = ArchiveChain.verify(folder: dossier, keys: try cles(Fixe.cle))
        XCTAssertFalse(report.isIntact)
        XCTAssertEqual(report.intactThrough, 3)
        XCTAssertTrue(report.problems.contains { $0.contains("tronqué") }, "\(report.problems)")
        XCTAssertTrue(report.problems.contains { $0.contains("rang 4 manque") }, "\(report.problems)")
        XCTAssertThrowsError(try ArchiveChain.restore(folder: dossier, keys: try cles(Fixe.cle)))
        // Un fichier vide est refusé de la même façon.
        try Data().write(to: urls[3])
        XCTAssertEqual(ArchiveChain.verify(folder: dossier).intactThrough, 3)
    }

    /// Deux lots dont on échange les rangs dans l'en-tête ne trompent personne.
    func testReorderedLotsAreRefused() throws {
        let urls = try ecrireSuite(4, dans: dossier)
        var second = try Data(contentsOf: urls[1]), third = try Data(contentsOf: urls[2])
        second[47] = 3 // rang, octet de poids faible
        third[47] = 2
        try second.write(to: urls[1])
        try third.write(to: urls[2])
        let sansCle = ArchiveChain.verify(folder: dossier)
        XCTAssertFalse(sansCle.isIntact)
        XCTAssertEqual(sansCle.intactThrough, 1)
        let avecCle = ArchiveChain.verify(folder: dossier, keys: try cles(Fixe.cle))
        XCTAssertEqual(avecCle.authenticated, 2, "les deux lots maquillés échouent au contrôle d'authenticité")
        XCTAssertThrowsError(try ArchiveChain.restore(folder: dossier, keys: try cles(Fixe.cle)))
    }

    func testDuplicatedRankIsRefused() throws {
        let urls = try ecrireSuite(3, dans: dossier)
        try FileManager.default.copyItem(at: urls[1], to: dossier.appendingPathComponent("gp-copie-du-lot-2.gpar"))
        let report = ArchiveChain.verify(folder: dossier)
        XCTAssertEqual(report.intactThrough, 1)
        XCTAssertTrue(report.problems.contains { $0.contains("rang 2 est porté par 2 fichiers") }, "\(report.problems)")
        XCTAssertThrowsError(try ArchiveChain.restore(folder: dossier, keys: try cles(Fixe.cle)))
    }

    /// Un lot authentique d'une autre archive, mis à la place d'un lot de même rang, est refusé.
    func testLotFromAnotherArchiveIsRefused() throws {
        let urls = try ecrireSuite(3, dans: dossier)
        let autre = root.appendingPathComponent("autre", isDirectory: true)
        try FileManager.default.createDirectory(at: autre, withIntermediateDirectories: true)
        let etranger = try ArchiveFormat.seal(try ArchiveJSON.encoder.encode(ArchivePayload(source: "essai", cursor: nil, events: [Fixe.evenement(99)])),
                                              key: Fixe.cle, batchID: ArchiveBatchID(Data(repeating: 9, count: 16)), sequence: 2,
                                              previousDigest: ArchiveFormat.sha256(Data("autre archive".utf8)), source: "essai",
                                              createdAt: Fixe.t0)
        try etranger.write(to: urls[1])
        let report = ArchiveChain.verify(folder: dossier, keys: try cles(Fixe.cle))
        XCTAssertEqual(report.authenticated, 3, "le lot étranger est authentique, mais il n'est pas à sa place")
        XCTAssertEqual(report.intactThrough, 1)
        XCTAssertTrue(report.problems.contains { $0.contains("rang 2 ne suit pas") }, "\(report.problems)")
        XCTAssertTrue(report.problems.contains { $0.contains("rang 3 ne suit pas") }, "\(report.problems)")
    }

    /// Après une rotation, la suite continue. Sans l'ancienne clé, les anciens lots restent tenus par les empreintes,
    /// mais la relecture complète demande toutes les clés.
    func testRotationKeepsOneChainAcrossKeys() throws {
        let urls = try ecrireSuite(2, dans: dossier)
        let digest = ArchiveFormat.sha256(try Data(contentsOf: urls[1]))
        try ecrireSuite(2, dans: dossier, cle: Fixe.autreCle, depuis: 3, precedent: digest)
        let nouvelleSeule = ArchiveChain.verify(folder: dossier, keys: try cles(Fixe.autreCle))
        XCTAssertTrue(nouvelleSeule.isIntact, "\(nouvelleSeule.problems)")
        XCTAssertEqual([nouvelleSeule.lots, nouvelleSeule.authenticated, nouvelleSeule.withoutKey, nouvelleSeule.intactThrough], [4, 2, 2, 4])
        XCTAssertThrowsError(try ArchiveChain.restore(folder: dossier, keys: try cles(Fixe.autreCle))) {
            XCTAssertEqual($0 as? ArchiveError, .missingKey)
        }
        XCTAssertEqual(identifiants(try ArchiveChain.restore(folder: dossier, keys: try cles(Fixe.cle, Fixe.autreCle))),
                       (1...4).map { "fictif-\($0)" })
    }

    func testEmptyFolderHasNothingToRestore() throws {
        try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        let report = ArchiveChain.verify(folder: dossier)
        XCTAssertEqual(report.lots, 0)
        XCTAssertTrue(report.isIntact)
        XCTAssertThrowsError(try ArchiveChain.restore(folder: dossier, keys: try cles(Fixe.cle)))
    }

    func testContentOfAnUnknownSchemaIsRefused() throws {
        try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        let contenu = Data(#"{"events":[{"date":1,"fields":{},"id":"x","kind":"k"}],"schema":2,"source":"essai"}"#.utf8)
        let sealed = try ArchiveFormat.seal(contenu, key: Fixe.cle, batchID: ArchiveBatchID(Data(repeating: 1, count: 16)), sequence: 1,
                                            previousDigest: ArchiveFormat.firstDigest, source: "essai", createdAt: Fixe.t0)
        try sealed.write(to: dossier.appendingPathComponent("gp-1.gpar"))
        let report = ArchiveChain.verify(folder: dossier, keys: try cles(Fixe.cle))
        XCTAssertTrue(report.problems.contains { $0.contains("schéma") }, "\(report.problems)")
    }

    func testOnDemandFilesAreRecognized() {
        XCTAssertTrue(ArchiveFiles.isDataless(flags: UInt32(SF_DATALESS)))
        XCTAssertTrue(ArchiveFiles.isDataless(flags: UInt32(SF_DATALESS) | UInt32(UF_HIDDEN)))
        XCTAssertFalse(ArchiveFiles.isDataless(flags: 0))
        XCTAssertFalse(ArchiveFiles.isDataless(flags: UInt32(UF_HIDDEN)))
    }
}
