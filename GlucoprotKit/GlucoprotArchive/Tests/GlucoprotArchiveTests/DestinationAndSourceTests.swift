import CryptoKit
import XCTest
@testable import GlucoprotArchive

/// Journal fictif que l'essai modifie entre deux lectures.
private final class Journal: @unchecked Sendable {
    var records: [ArchiveEvent] = []
}

/// Faux lecteur Apple Santé : deux pages de changements, puis plus rien. Valeurs fictives.
private final class FauxLecteur: HealthAnchoredReader, @unchecked Sendable {
    var anchors: [Data?] = []
    var failure: Error?

    static func mesure(_ n: Int) -> ArchiveEvent {
        ArchiveEvent(id: "mesure-fictive-\(n)", date: Fixe.t0.addingTimeInterval(Double(n) * 300), kind: "mesure.fictive",
                     fields: ["valeur": "valeur fictive \(n)"])
    }

    func changes(anchor: Data?, limit: Int) async throws -> HealthChanges {
        anchors.append(anchor)
        if let failure { throw failure }
        switch anchor {
        case nil:
            return HealthChanges(added: [Self.mesure(0), Self.mesure(1)], deletedIDs: [], anchor: Data([1]), hasMore: true)
        case Data([1]):
            return HealthChanges(added: [Self.mesure(2)], deletedIDs: ["mesure-fictive-0"], anchor: Data([2]), hasMore: false,
                                 incompleteReason: "iPhone verrouillé pendant une partie de la période.")
        default:
            return HealthChanges(added: [], deletedIDs: [], anchor: anchor ?? Data(), hasMore: false)
        }
    }
}

final class DestinationAndSourceTests: ArchiveTestCase {
    private func droits(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func refuse(_ operation: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line,
                        _ check: (ArchiveError) -> Bool) async {
        do {
            try await operation()
            XCTFail("aucune erreur", file: file, line: line)
        } catch {
            guard let refus = error as? ArchiveError, check(refus) else {
                return XCTFail("erreur inattendue : \(error)", file: file, line: line)
            }
        }
    }

    /// Dossier d'archive d'un iPhone fictif, rempli par le moteur, destination Mac activée.
    private func dossierTire(_ count: Int) async throws -> (lignes: [ArchiveLot], cles: MemoryKeyStore) {
        let cles = MemoryKeyStore()
        let engine = ArchiveEngine(folder: folder, sources: [SourceFictive(count: count)], drive: FauxDrive(), keys: cles,
                                   now: { Fixe.t0 })
        try await engine.confirmRecovery(try await engine.recoveryCodes()[0])
        _ = try await engine.test(.mac)
        try await engine.setEnabled(.mac, true)
        return (try await engine.synchronize().lots, cles)
    }

    // MARK: Destinations

    func testGoogleDriveSaysNotConfiguredForEveryOperation() async {
        let google = GoogleDriveDestination()
        let attendu = ArchiveError.notConfigured(GoogleDriveDestination.message)
        XCTAssertTrue(GoogleDriveDestination.message.contains("non configuré"))
        XCTAssertEqual(attendu.localizedDescription, GoogleDriveDestination.message)
        let file = root.appendingPathComponent("absent.gpar")
        await refuse({ try await google.test() }) { $0 == attendu }
        await refuse({ _ = try await google.find(name: "x") }) { $0 == attendu }
        await refuse({ try await google.upload(file: file, name: "x", resume: nil) { _ in } }) { $0 == attendu }
        await refuse({ _ = try await google.download(name: "x") }) { $0 == attendu }
        await refuse({ try await google.quarantine(name: "x") }) { $0 == attendu }
    }

    func testFolderDestinationStoresPrivatelyAndNeverLeavesItsFolder() async throws {
        let dossier = root.appendingPathComponent("copie", isDirectory: true)
        let destination = FolderDestination(folder: dossier)
        try await destination.test()
        let origine = try ecrireSuite(1, dans: root.appendingPathComponent("origine", isDirectory: true))[0]
        let name = origine.lastPathComponent
        let data = try Data(contentsOf: origine)
        let avant = try await destination.find(name: name)
        XCTAssertNil(avant)
        try await destination.upload(file: origine, name: name, resume: nil) { _ in }
        let present = try await destination.find(name: name)
        XCTAssertEqual(present?.size, data.count)
        XCTAssertEqual(present?.sha256, ArchiveFormat.hex(ArchiveFormat.sha256(data)))
        let relu = try await destination.download(name: name)
        XCTAssertEqual(relu, data)
        XCTAssertEqual(try droits(dossier), 0o700)
        XCTAssertEqual(try droits(dossier.appendingPathComponent(name)), 0o600)

        // Un nom qui n'est pas un nom de lot ne désigne jamais un autre dossier ni un fichier caché.
        for mauvais in ["../evasion.gpar", "a/b.gpar", ".cache.gpar", "gp-00000001-essai-zz.gpar", "", "etat.json",
                        "gp-00000001-../x-00000000000000000000000000000000.gpar"] {
            await refuse({ _ = try await destination.find(name: mauvais) }) { if case .malformed = $0 { return true } else { return false } }
            await refuse({ try await destination.upload(file: origine, name: mauvais, resume: nil) { _ in } }) {
                if case .malformed = $0 { return true } else { return false }
            }
            await refuse({ _ = try await destination.download(name: mauvais) }) { if case .malformed = $0 { return true } else { return false } }
            await refuse({ try await destination.quarantine(name: mauvais) }) { if case .malformed = $0 { return true } else { return false } }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["copie", "origine"])

        // La quarantaine met à part, elle n'efface pas.
        try await destination.quarantine(name: name)
        let apres = try await destination.find(name: name)
        XCTAssertNil(apres)
        let restes = try FileManager.default.contentsOfDirectory(atPath: dossier.path)
        XCTAssertEqual(restes.count, 1)
        XCTAssertTrue(restes[0].hasPrefix(name + ".quarantaine-"), "\(restes)")
        XCTAssertEqual(try Data(contentsOf: dossier.appendingPathComponent(restes[0])), data)
    }

    // MARK: Sources

    func testJournalSourceArchivesNewAndModifiedRecordsOnce() async throws {
        let journal = Journal()
        journal.records = (0..<5).map(Fixe.evenement).reversed()
        let source = JournalSource(id: "alertes") { journal.records }
        var batch = try await source.events(after: nil, limit: 3)
        XCTAssertEqual(batch.events.map(\.id), ["fictif-0", "fictif-1", "fictif-2"], "du plus ancien au plus récent")
        XCTAssertTrue(batch.hasMore)
        batch = try await source.events(after: batch.cursor, limit: 3)
        XCTAssertEqual(batch.events.map(\.id), ["fictif-3", "fictif-4"])
        XCTAssertFalse(batch.hasMore)
        let cursor = batch.cursor
        batch = try await source.events(after: cursor, limit: 3)
        XCTAssertTrue(batch.events.isEmpty, "rien n'est archivé deux fois")

        // Un enregistrement modifié, un nouveau et un retiré du journal.
        journal.records[0].fields["texte"] = "Texte fictif modifié."
        journal.records.append(Fixe.evenement(9))
        journal.records.removeAll { $0.id == "fictif-1" }
        batch = try await source.events(after: cursor, limit: 10)
        XCTAssertEqual(batch.events.map(\.id), ["fictif-4", "fictif-9"])
        XCTAssertEqual(batch.events[0].fields["texte"], "Texte fictif modifié.")
        XCTAssertEqual(batch.cursor?.split(separator: " ").count, 5)
        // Le curseur ne contient que des empreintes, aucun texte du journal.
        XCTAssertNil(batch.cursor?.range(of: "fictif"))

        // Journal illisible : une erreur, donc ni lot ni curseur.
        let illisible = JournalSource(id: "alertes") { throw ArchiveError.unreachable("Journal fictif illisible.") }
        await refuse({ _ = try await illisible.events(after: nil, limit: 3) }) { $0 == .unreachable("Journal fictif illisible.") }
    }

    /// Lecture ancrée d'Apple Santé, avec un faux lecteur : l'ancre n'avance qu'avec l'écriture durable du lot,
    /// une suppression est archivée comme un événement, une couverture incomplète est dite et gardée dans le lot.
    func testHealthAnchoredSourceMovesItsAnchorOnlyWithADurableLot() async throws {
        let lecteur = FauxLecteur()
        let cles = MemoryKeyStore()
        let engine = ArchiveEngine(folder: folder, sources: [HealthAnchoredSource(id: "sante.fictive", reader: lecteur)],
                                   drive: FauxDrive(), keys: cles, now: { Fixe.t0 })
        try await engine.confirmRecovery(try await engine.recoveryCodes()[0])
        _ = try await engine.test(.mac)
        try await engine.setEnabled(.mac, true)

        // iPhone verrouillé : la lecture échoue, aucune ancre n'est retenue.
        lecteur.failure = ArchiveError.unreachable("Apple Santé illisible : iPhone verrouillé.")
        var status = try await engine.synchronize()
        XCTAssertTrue(status.lots.isEmpty)
        XCTAssertEqual(status.coverageWarnings["sante.fictive"], "Couverture incomplète : Apple Santé illisible : iPhone verrouillé.")
        lecteur.failure = nil
        status = try await engine.synchronize()
        XCTAssertEqual(lecteur.anchors, [nil, nil, Data([1])], "la lecture reprend de la même ancre après l'échec")
        XCTAssertEqual(status.lots.count, 2)
        XCTAssertEqual(status.coverageWarnings["sante.fictive"], "Couverture incomplète : iPhone verrouillé pendant une partie de la période.")

        let relu = try ArchiveChain.restore(folder: lots, keys: cles, expected: status.lots)
        XCTAssertEqual(relu[0].events, [FauxLecteur.mesure(0), FauxLecteur.mesure(1)])
        XCTAssertEqual(relu[0].cursor, Data([1]).base64EncodedString())
        XCTAssertNil(relu[0].incomplete)
        XCTAssertEqual(relu[1].events.map(\.kind), ["mesure.fictive", HealthAnchoredSource.deletionKind])
        XCTAssertEqual(relu[1].events[1].id, "mesure-fictive-0", "la suppression est archivée, rien n'est retiré des lots précédents")
        XCTAssertEqual(relu[1].cursor, Data([2]).base64EncodedString())
        XCTAssertEqual(relu[1].incomplete, "iPhone verrouillé pendant une partie de la période.")
        // La période du manifeste ignore la date inconnue d'une suppression.
        XCTAssertEqual(status.lots[1].periodStart, FauxLecteur.mesure(2).date)

        status = try await engine.synchronize()
        XCTAssertEqual(lecteur.anchors.last, Data([2]))
        XCTAssertEqual(status.lots.count, 2)
    }

    // MARK: Copie Mac

    func testMacCopyVerifiesCopiesAndWritesReceiptsOnce() async throws {
        let (lignes, cles) = try await dossierTire(1_201)
        let etat = try Data(contentsOf: folder.appendingPathComponent("etat.json"))
        let mac = root.appendingPathComponent("mac", isDirectory: true)
        var report = try await MacCopier.run(from: folder, to: mac, now: Fixe.t0)
        XCTAssertEqual([report.copied, report.verified], [3, 3])
        XCTAssertTrue(report.failures.isEmpty, "\(report.failures)")
        XCTAssertEqual(lotFiles(mac), lignes.map(\.fileName))
        for ligne in lignes {
            XCTAssertEqual(try Data(contentsOf: mac.appendingPathComponent(ligne.fileName)),
                           try Data(contentsOf: lots.appendingPathComponent(ligne.fileName)))
            XCTAssertEqual(try droits(mac.appendingPathComponent(ligne.fileName)), 0o600)
        }
        XCTAssertEqual(try droits(mac), 0o700)
        let recus = try Data(contentsOf: mac.appendingPathComponent(MacCopier.receiptsName))
        let lus = try ArchiveJSON.decoder.decode(MacReceipts.self, from: recus)
        XCTAssertEqual(lus.receipts.map(\.sequence), [1, 2, 3])
        XCTAssertEqual(lus.receipts.map(\.sha256), lignes.map(\.sha256))

        // Second passage : rien à copier, les reçus ne changent pas.
        report = try await MacCopier.run(from: folder, to: mac, now: Fixe.t0.addingTimeInterval(86_400))
        XCTAssertEqual([report.copied, report.verified], [0, 3])
        XCTAssertEqual(try Data(contentsOf: mac.appendingPathComponent(MacCopier.receiptsName)), recus)
        // Le dossier tiré de l'iPhone n'est jamais modifié par l'outil du Mac.
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("etat.json")), etat)
        XCTAssertEqual(lotFiles(lots), lignes.map(\.fileName))
        // La copie du Mac se relit seule, avec les clés : restauration séparée de l'iPhone.
        XCTAssertEqual(try ArchiveChain.restore(folder: mac, keys: cles, expected: lignes).flatMap(\.events).count, 1_201)
    }

    func testDamagedPulledLotGetsNoReceiptNorItsSuccessors() async throws {
        let (lignes, _) = try await dossierTire(1_201)
        let abime = lots.appendingPathComponent(lignes[1].fileName)
        var data = try Data(contentsOf: abime)
        data[200] ^= 1
        try data.write(to: abime)
        let mac = root.appendingPathComponent("mac", isDirectory: true)
        var report = try await MacCopier.run(from: folder, to: mac, now: Fixe.t0)
        XCTAssertEqual([report.copied, report.verified], [2, 1], "le lot 3 est copié mais sans reçu : le lot 2 manque avant lui")
        XCTAssertTrue(report.failures.contains { $0.contains("rang 2") && $0.contains("empreinte") }, "\(report.failures)")
        XCTAssertTrue(report.failures.contains { $0.contains("rang 2 manque") }, "\(report.failures)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: mac.appendingPathComponent(lignes[1].fileName).path))
        var recus = try ArchiveJSON.decoder.decode(MacReceipts.self, from: Data(contentsOf: mac.appendingPathComponent(MacCopier.receiptsName)))
        XCTAssertEqual(recus.receipts.map(\.sequence), [1])

        // Lot absent du dossier tiré : même refus.
        try FileManager.default.moveItem(at: abime, to: root.appendingPathComponent("lot-2-abime.gpar"))
        report = try await MacCopier.run(from: folder, to: mac, now: Fixe.t0)
        XCTAssertEqual([report.copied, report.verified], [0, 1])
        XCTAssertTrue(report.failures.contains { $0.contains("rang 2") && $0.contains("absent") }, "\(report.failures)")

        // Le lot intact revenu, le passage suivant complète la copie et les reçus.
        data[200] ^= 1
        try data.write(to: abime)
        report = try await MacCopier.run(from: folder, to: mac, now: Fixe.t0)
        XCTAssertEqual([report.copied, report.verified], [1, 3])
        XCTAssertTrue(report.failures.isEmpty, "\(report.failures)")
        recus = try ArchiveJSON.decoder.decode(MacReceipts.self, from: Data(contentsOf: mac.appendingPathComponent(MacCopier.receiptsName)))
        XCTAssertEqual(recus.receipts.map(\.sequence), [1, 2, 3])
    }

    /// Dans les fichiers eux-mêmes, aucune empreinte ne tient le dernier lot. Les reçus du Mac la portent : le
    /// contrôle de la copie contre ses reçus voit un dernier lot modifié ou disparu.
    func testMacCopyIsCheckedAgainstItsReceipts() async throws {
        let (lignes, _) = try await dossierTire(1_201)
        let mac = root.appendingPathComponent("mac", isDirectory: true)
        try await MacCopier.run(from: folder, to: mac, now: Fixe.t0)
        let recus = try XCTUnwrap(try MacCopier.storedReceipts(in: mac))
        XCTAssertEqual(recus.receipts.map(\.sequence), [1, 2, 3])
        XCTAssertTrue(ArchiveChain.verify(folder: mac, receipts: recus).isIntact)
        XCTAssertNil(try MacCopier.storedReceipts(in: lots), "aucun reçu dans le dossier de l'iPhone")

        // Dernier lot modifié d'un octet : la suite seule ne le voit pas, les reçus le voient.
        let dernier = mac.appendingPathComponent(lignes[2].fileName)
        var data = try Data(contentsOf: dernier)
        data[200] ^= 1
        try data.write(to: dernier)
        XCTAssertTrue(ArchiveChain.verify(folder: mac).isIntact, "limite connue du contrôle sans clé ni manifeste")
        var report = ArchiveChain.verify(folder: mac, receipts: recus)
        XCTAssertEqual(report.intactThrough, 2)
        XCTAssertTrue(report.problems.contains { $0.contains("rang 3 diffère du manifeste") }, "\(report.problems)")

        // Dernier lot disparu : même refus.
        try FileManager.default.moveItem(at: dernier, to: root.appendingPathComponent("lot-3-ecarte.gpar"))
        XCTAssertTrue(ArchiveChain.verify(folder: mac).isIntact, "limite connue du contrôle sans clé ni manifeste")
        report = ArchiveChain.verify(folder: mac, receipts: recus)
        XCTAssertEqual(report.intactThrough, 2)
        XCTAssertTrue(report.problems.contains { $0.contains("rang 3, inscrit au manifeste, manque") }, "\(report.problems)")

        // Fichier de reçus illisible : une erreur, jamais « aucun reçu », et il n'est pas réécrit.
        let illisible = Data("pas du JSON".utf8)
        try illisible.write(to: mac.appendingPathComponent(MacCopier.receiptsName))
        XCTAssertThrowsError(try MacCopier.storedReceipts(in: mac))
        await refuse({ try await MacCopier.run(from: self.folder, to: mac) }) { if case .storage = $0 { return true } else { return false } }
        XCTAssertEqual(try Data(contentsOf: mac.appendingPathComponent(MacCopier.receiptsName)), illisible)
    }

    func testDifferingMacCopyIsSetAsideAndReplaced() async throws {
        let (lignes, _) = try await dossierTire(3)
        let mac = root.appendingPathComponent("mac", isDirectory: true)
        try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
        try Data("ancienne copie fictive".utf8).write(to: mac.appendingPathComponent(lignes[0].fileName))
        let report = try await MacCopier.run(from: folder, to: mac, now: Fixe.t0)
        XCTAssertEqual([report.copied, report.verified], [1, 1])
        let noms = try FileManager.default.contentsOfDirectory(atPath: mac.path)
        let ecartee = try XCTUnwrap(noms.first { $0.contains(".quarantaine-") }, "\(noms)")
        XCTAssertEqual(try Data(contentsOf: mac.appendingPathComponent(ecartee)), Data("ancienne copie fictive".utf8))
        XCTAssertEqual(try Data(contentsOf: mac.appendingPathComponent(lignes[0].fileName)),
                       try Data(contentsOf: lots.appendingPathComponent(lignes[0].fileName)))
    }

    /// Un dossier synchronisé avec un service en ligne n'est pas une copie Mac indépendante.
    func testSyncedFoldersAreNotAMacCopy() async throws {
        let synchronises = ["/Users/fictif/Library/CloudStorage/GoogleDrive-fictif/Mon Drive/Archives",
                            "/Users/fictif/Library/Mobile Documents/com~apple~CloudDocs/Archives",
                            "/Users/fictif/Dropbox/Archives", "/Users/fictif/OneDrive/Archives", "/Volumes/GoogleDrive/Archives"]
        for chemin in synchronises {
            XCTAssertThrowsError(try MacCopier.checkPrivate(URL(fileURLWithPath: chemin, isDirectory: true)), chemin)
        }
        XCTAssertNoThrow(try MacCopier.checkPrivate(root))
        _ = try await dossierTire(3)
        await refuse({ try await MacCopier.run(from: self.folder, to: URL(fileURLWithPath: synchronises[0], isDirectory: true)) }) {
            if case .storage = $0 { return true } else { return false }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/Users/fictif"))
    }

    func testPulledQueueThatNamesAnotherFolderIsRefused() async throws {
        let zeros = String(repeating: "0", count: 32)
        var state = ArchiveState()
        state.lots = [ArchiveLot(sequence: 1, batchID: zeros, source: "essai", fileName: "../../evasion.gpar", createdAt: Fixe.t0,
                                 periodStart: Fixe.t0, periodEnd: Fixe.t0, size: 1, sha256: zeros + zeros, keyID: zeros)]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ArchiveJSON.encoder.encode(state).write(to: folder.appendingPathComponent("etat.json"))
        let mac = root.appendingPathComponent("mac", isDirectory: true)
        await refuse({ try await MacCopier.run(from: self.folder, to: mac) }) { if case .storage = $0 { return true } else { return false } }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["archive"])
        // Dossier tiré sans file d'archivage : refus clair, rien n'est créé.
        await refuse({ try await MacCopier.run(from: self.root.appendingPathComponent("vide"), to: mac) }) {
            if case .storage = $0 { return true } else { return false }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: mac.path))
    }
}
