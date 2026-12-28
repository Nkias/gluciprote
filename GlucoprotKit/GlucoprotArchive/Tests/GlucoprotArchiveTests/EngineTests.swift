import CryptoKit
import XCTest
@testable import GlucoprotArchive

/// Trousseau fictif que l'on peut verrouiller : chaque accès lève alors une erreur, comme un trousseau verrouillé.
private final class ClesVerrouillables: ArchiveKeyStore, @unchecked Sendable {
    let inner = MemoryKeyStore()
    var locked = false
    var lookupLocked = false

    private func check(_ flag: Bool) throws {
        if flag { throw ArchiveError.storage("Trousseau fictif verrouillé.") }
    }

    func currentKey() throws -> SymmetricKey? { try check(locked); return try inner.currentKey() }
    func key(id: Data) throws -> SymmetricKey? { try check(locked || lookupLocked); return try inner.key(id: id) }
    func allKeys() throws -> [SymmetricKey] { try check(locked); return try inner.allKeys() }
    func add(_ key: SymmetricKey) throws { try check(locked); try inner.add(key) }
}

/// Source qui attend qu'on la libère : un passage reste en cours le temps voulu. Une fois libérée, elle n'attend plus.
private final class SourceLente: ArchiveSource, @unchecked Sendable {
    let id = "lente"
    let entree: XCTestExpectation
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var libre = false

    init() {
        entree = XCTestExpectation(description: "la source est en cours de lecture")
        entree.assertForOverFulfill = false
    }

    func events(after cursor: String?, limit: Int) async throws -> ArchiveBatch {
        await withCheckedContinuation { (waiting: CheckedContinuation<Void, Never>) in
            let attendre: Bool = lock.withLock {
                if libre { return false }
                continuation = waiting
                return true
            }
            entree.fulfill()
            if !attendre { waiting.resume() }
        }
        return ArchiveBatch(events: [], cursor: cursor)
    }

    func liberer() {
        lock.withLock {
            libre = true
            continuation?.resume()
            continuation = nil
        }
    }
}

/// Source défectueuse : elle rend toujours le même enregistrement et prétend en avoir d'autres.
private struct SourceBloquee: ArchiveSource {
    let id = "bloquee"
    func events(after cursor: String?, limit: Int) async throws -> ArchiveBatch {
        ArchiveBatch(events: [Fixe.evenement(0)], cursor: cursor, hasMore: true)
    }
}

final class EngineTests: ArchiveTestCase {
    private let horloge = Horloge()
    private let cles = MemoryKeyStore()
    private let drive = FauxDrive()

    private func moteur(_ sources: [ArchiveSource], drive: ArchiveDestination? = nil, cles: ArchiveKeyStore? = nil,
                        lotsPerPass: Int = ArchiveEngine.defaultLotsPerPass) -> ArchiveEngine {
        let horloge = self.horloge
        return ArchiveEngine(folder: folder, sources: sources, drive: drive ?? self.drive, keys: cles ?? self.cles,
                             lotsPerPass: lotsPerPass, now: { horloge.now })
    }

    /// Parcours de l'écran : afficher le code, le ressaisir, tester la destination puis l'activer.
    private func activer(_ engine: ArchiveEngine, _ destinations: ArchiveDestinationID...) async throws {
        try await engine.confirmRecovery(try await engine.recoveryCodes()[0])
        for destination in destinations {
            _ = try await engine.test(destination)
            try await engine.setEnabled(destination, true)
        }
    }

    private func refuse(_ expected: ArchiveError, file: StaticString = #filePath, line: UInt = #line,
                        _ operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("aucune erreur", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ArchiveError, expected, file: file, line: line)
        }
    }

    private var etatURL: URL { folder.appendingPathComponent("etat.json") }

    private func droits(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    // MARK: Désactivé par défaut, activation

    func testDisabledByDefaultReadsAndWritesNothing() async throws {
        let source = SourceFictive()
        let engine = moteur([source])
        let status = try await engine.synchronize()
        XCTAssertFalse(status.anyEnabled)
        XCTAssertFalse(status.recoveryConfirmed)
        XCTAssertTrue(status.lots.isEmpty)
        XCTAssertTrue(source.cursors.isEmpty, "aucune source n'est lue")
        XCTAssertNil(try cles.currentKey(), "aucune clé n'est créée")
        XCTAssertEqual(drive.uploads, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "aucun fichier n'est écrit")
    }

    func testActivationNeedsTheCodeTypedBackThenASuccessfulTest() async throws {
        let source = SourceFictive()
        let engine = moteur([source])
        await refuse(.recoveryNotConfirmed) { try await engine.setEnabled(.mac, true) }
        await refuse(.recoveryNotConfirmed) { _ = try await engine.test(.mac) }

        let codes = try await engine.recoveryCodes()
        XCTAssertEqual(codes.count, 1)
        let encore = try await engine.recoveryCodes()
        XCTAssertEqual(encore, codes, "afficher deux fois le code ne crée pas une seconde clé")
        // Un code mal recopié ou celui d'une autre clé ne confirme rien.
        let fautif = String(codes[0].dropLast()) + (codes[0].hasSuffix("A") ? "B" : "A")
        for mauvais in [fautif, RecoveryCode.encode(Fixe.autreCle), ""] {
            do {
                try await engine.confirmRecovery(mauvais)
                XCTFail("code accepté à tort")
            } catch {
                guard case ArchiveError.malformed = error else { return XCTFail("\(error)") }
            }
        }
        var status = try await engine.status()
        XCTAssertFalse(status.recoveryConfirmed)

        try await engine.confirmRecovery(codes[0].lowercased())
        status = try await engine.status()
        XCTAssertTrue(status.recoveryConfirmed)
        await refuse(.notTested) { try await engine.setEnabled(.mac, true) }
        status = try await engine.synchronize()
        XCTAssertFalse(status.anyEnabled)
        XCTAssertTrue(source.cursors.isEmpty, "rien n'est lu avant l'activation explicite")

        let message = try await engine.test(.mac)
        XCTAssertTrue(message.contains("depuis le Mac"))
        try await engine.setEnabled(.mac, true)
        status = try await engine.synchronize()
        XCTAssertTrue(status.isEnabled(.mac))
        XCTAssertTrue(status.isTested(.mac))
        XCTAssertFalse(status.isEnabled(.drive))
        XCTAssertEqual(status.lots.count, 1)
        XCTAssertEqual(status.state(of: status.lots[0]), .waitingTransfer)

        // Désactiver n'efface aucune archive et arrête la collecte.
        try await engine.setEnabled(.mac, false)
        source.events += [Fixe.evenement(7)]
        status = try await engine.synchronize()
        XCTAssertFalse(status.anyEnabled)
        XCTAssertEqual(status.lots.count, 1)
        XCTAssertEqual(status.state(of: status.lots[0]), .localVerified)
        XCTAssertEqual(lotFiles(lots), status.lots.map(\.fileName))
    }

    func testGoogleDriveIsNotConfiguredAndCannotBeEnabled() async throws {
        let source = SourceFictive()
        let engine = moteur([source], drive: GoogleDriveDestination())
        try await engine.confirmRecovery(try await engine.recoveryCodes()[0])
        await refuse(.notConfigured(GoogleDriveDestination.message)) { _ = try await engine.test(.drive) }
        await refuse(.notTested) { try await engine.setEnabled(.drive, true) }
        let status = try await engine.synchronize()
        XCTAssertFalse(status.anyEnabled)
        XCTAssertFalse(status.isTested(.drive))
        XCTAssertTrue(source.cursors.isEmpty)
    }

    /// Ligne de la Configuration : elle ne lit que le fichier d'état, sans trousseau, sans source et sans rien écrire.
    func testSummaryReadsOnlyTheQueueFile() async throws {
        let verrou = ClesVerrouillables()
        let source = SourceFictive()
        var engine = moteur([source], cles: verrou)
        var enabled = await engine.anyDestinationEnabled()
        XCTAssertFalse(enabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "aucun fichier n'est écrit")

        try await activer(engine, .mac)
        // Nouveau moteur, comme au lancement de l'application, trousseau encore verrouillé.
        verrou.locked = true
        engine = moteur([source], cles: verrou)
        enabled = await engine.anyDestinationEnabled()
        XCTAssertTrue(enabled)
        XCTAssertTrue(source.cursors.isEmpty, "aucune source n'est lue")
        verrou.locked = false
        try await engine.setEnabled(.mac, false)
        enabled = await engine.anyDestinationEnabled()
        XCTAssertFalse(enabled)

        // File illisible : la ligne ne prétend rien, l'écran dit l'erreur, le fichier reste tel quel.
        let contenu = Data("pas du JSON".utf8)
        try contenu.write(to: etatURL)
        enabled = await engine.anyDestinationEnabled()
        XCTAssertFalse(enabled)
        XCTAssertEqual(try Data(contentsOf: etatURL), contenu)
    }

    // MARK: Collecte, ordre, absence de trou

    func testLargeSourceIsSplitIntoChainedLotsAndReadBackInOrder() async throws {
        let source = SourceFictive(count: 1_201)
        let engine = moteur([source])
        try await activer(engine, .mac)
        let status = try await engine.synchronize()
        XCTAssertEqual(status.lots.map(\.sequence), [1, 2, 3])
        XCTAssertEqual(source.cursors, [nil, "500", "1000"])
        XCTAssertEqual(lotFiles(lots), status.lots.map(\.fileName))

        // Chaque lot relu depuis le disque : rang, empreinte du précédent, manifeste, aucun texte clair.
        var previous = ArchiveFormat.firstDigest
        for lot in status.lots {
            let data = try Data(contentsOf: lots.appendingPathComponent(lot.fileName))
            let header = try ArchiveFormat.header(of: data)
            XCTAssertEqual(header.sequence, lot.sequence)
            XCTAssertEqual(header.previousDigest, previous)
            XCTAssertEqual(header.createdAt, horloge.now)
            XCTAssertEqual(ArchiveFormat.hex(ArchiveFormat.sha256(data)), lot.sha256)
            XCTAssertEqual(data.count, lot.size)
            XCTAssertNil(data.range(of: Data("fictif".utf8)))
            XCTAssertTrue(ArchiveLot.isValidFileName(lot.fileName), lot.fileName)
            XCTAssertEqual(try droits(lots.appendingPathComponent(lot.fileName)), 0o600)
            previous = ArchiveFormat.sha256(data)
        }
        XCTAssertEqual(status.lots[0].periodStart, source.events[0].date)
        XCTAssertEqual(status.lots[0].periodEnd, source.events[499].date)
        XCTAssertEqual(Set(status.lots.map(\.batchID)).count, 3)

        let report = try await engine.verify()
        XCTAssertTrue(report.isIntact, "\(report.problems)")
        XCTAssertEqual([report.lots, report.authenticated, report.events, report.intactThrough], [3, 3, 1_201, 3])
        let relu = try ArchiveChain.restore(folder: lots, keys: cles, expected: status.lots)
        XCTAssertEqual(relu.flatMap(\.events), source.events, "aller et retour complet, dans l'ordre, sans trou ni doublon")
        XCTAssertEqual(relu.map(\.cursor), ["500", "1000", "1201"])

        // Second passage : rien de nouveau, aucun lot en double.
        let again = try await engine.synchronize()
        XCTAssertEqual(again.lots, status.lots)
        XCTAssertEqual(source.cursors.last, "1201")
        let sample = try await engine.restoreSample()
        XCTAssertEqual([sample.eventCount, sample.lots, sample.authenticated], [201, 3, 3])
        XCTAssertEqual(sample.periodEnd, source.events[1_200].date)

        // Le module n'a écrit que dans son dossier, fermé aux autres comptes.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["archive"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["etat.json", "lots"])
        XCTAssertEqual(try droits(folder), 0o700)
        XCTAssertEqual(try droits(lots), 0o700)
        XCTAssertEqual(try droits(etatURL), 0o600)
    }

    func testCursorOnlyMovesWithADurableLot() async throws {
        let source = SourceFictive()
        let engine = moteur([source])
        try await activer(engine, .mac)

        // Lecture impossible : aucun lot, la couverture incomplète est dite.
        source.failure = ArchiveError.unreachable("Lecture fictive impossible.")
        var status = try await engine.synchronize()
        XCTAssertTrue(status.lots.isEmpty)
        XCTAssertEqual(status.coverageWarnings["essai"], "Couverture incomplète : Lecture fictive impossible.")

        // Écriture impossible : un fichier occupe la place du dossier des lots.
        source.failure = nil
        try Data("obstacle fictif".utf8).write(to: lots)
        status = try await engine.synchronize()
        XCTAssertTrue(status.lots.isEmpty)
        XCTAssertNotNil(status.coverageWarnings["essai"])

        // L'obstacle levé, la source repart du début : rien n'a été sauté, rien n'est en double.
        try FileManager.default.moveItem(at: lots, to: root.appendingPathComponent("obstacle"))
        status = try await engine.synchronize()
        XCTAssertEqual(status.lots.count, 1)
        XCTAssertTrue(status.coverageWarnings.isEmpty)
        XCTAssertEqual(source.cursors, [nil, nil, nil])
        XCTAssertEqual(try ArchiveChain.restore(folder: lots, keys: cles, expected: status.lots).flatMap(\.events), source.events)
    }

    /// Arrêt brutal entre l'écriture du lot et celle de la file : le lot est repris tel quel à la relance.
    func testStopBetweenTheLotAndTheQueueLosesNothingAndDuplicatesNothing() async throws {
        let source = SourceFictive()
        let engine = moteur([source])
        try await activer(engine, .mac)
        try await engine.synchronize()
        let avant = try Data(contentsOf: etatURL)
        source.events += (3..<6).map(Fixe.evenement)
        try await engine.synchronize()
        try avant.write(to: etatURL)

        let repris = moteur([source])
        var status = try await repris.status()
        XCTAssertEqual(status.lots.count, 1, "la file ne connaît pas encore le second lot")
        source.events += (6..<8).map(Fixe.evenement)
        status = try await repris.synchronize()
        XCTAssertEqual(status.lots.map(\.sequence), [1, 2, 3])
        XCTAssertEqual(source.cursors.last, "6", "la source repart du curseur porté par le lot repris")
        XCTAssertEqual(lotFiles(lots), status.lots.map(\.fileName))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("hors-suite").path))
        let relu = try ArchiveChain.restore(folder: lots, keys: cles, expected: status.lots)
        XCTAssertEqual(relu.flatMap(\.events), source.events, "ni doublon ni trou")
    }

    /// File perdue ou revenue en arrière (restauration d'une sauvegarde) : elle est reconstruite à partir des lots.
    func testLostQueueIsRebuiltFromTheLots() async throws {
        let source = SourceFictive(count: 1_201)
        let engine = moteur([source])
        try await activer(engine, .mac)
        let before = try await engine.synchronize()
        try FileManager.default.moveItem(at: etatURL, to: root.appendingPathComponent("etat-perdu.json"))

        let repris = moteur([source])
        let vide = try await repris.synchronize()
        XCTAssertTrue(vide.lots.isEmpty, "rien ne bouge tant que l'archivage n'est pas réactivé")
        try await activer(repris, .mac)
        let after = try await repris.synchronize()
        XCTAssertEqual(after.lots, before.lots)
        XCTAssertEqual(lotFiles(lots), before.lots.map(\.fileName), "aucun lot en double")
        XCTAssertEqual(source.cursors.last, "1201")
        let report = try await repris.verify()
        XCTAssertTrue(report.isIntact, "\(report.problems)")
    }

    func testFilesThatDoNotExtendTheArchiveAreSetAsideNeverDeleted() async throws {
        let source = SourceFictive()
        let engine = moteur([source])
        try await activer(engine, .mac)
        try await engine.synchronize()
        // Un fichier quelconque au nom de lot, et un lot authentique d'une autre archive.
        let intrus = lots.appendingPathComponent(ArchiveLot.fileName(sequence: 9, source: "essai",
                                                                      batchID: ArchiveBatchID(Data(repeating: 9, count: 16))))
        try Data("pas un lot".utf8).write(to: intrus)
        let etranger = try ecrireSuite(2, dans: root.appendingPathComponent("autre", isDirectory: true))[1]
        try FileManager.default.copyItem(at: etranger, to: lots.appendingPathComponent(etranger.lastPathComponent))

        let status = try await engine.synchronize()
        XCTAssertEqual(status.lots.count, 1)
        XCTAssertEqual(lotFiles(lots), status.lots.map(\.fileName))
        let aside = folder.appendingPathComponent("hors-suite", isDirectory: true)
        XCTAssertEqual(try Data(contentsOf: aside.appendingPathComponent(intrus.lastPathComponent)), Data("pas un lot".utf8))
        XCTAssertEqual(try Data(contentsOf: aside.appendingPathComponent(etranger.lastPathComponent)), try Data(contentsOf: etranger))
        let report = try await engine.verify()
        XCTAssertTrue(report.isIntact, "\(report.problems)")
    }

    func testSourceThatNeverAdvancesCannotFillTheDisk() async throws {
        let engine = moteur([SourceBloquee()], lotsPerPass: 3)
        try await activer(engine, .mac)
        var status = try await engine.synchronize()
        XCTAssertEqual(status.lots.count, 3, "le passage s'arrête au garde-fou")
        status = try await engine.synchronize()
        XCTAssertEqual(status.lots.count, 6)
    }

    func testSecondSynchronizationIsRefusedWhileOneRuns() async throws {
        let source = SourceLente()
        let engine = moteur([source])
        try await activer(engine, .mac)
        let premier = Task { try await engine.synchronize() }
        await fulfillment(of: [source.entree], timeout: 10)
        await refuse(.busy) { _ = try await engine.synchronize() }
        source.liberer()
        let status = try await premier.value
        XCTAssertTrue(status.lots.isEmpty)
        // Le passage terminé, un autre peut partir.
        try await engine.synchronize()
    }

    // MARK: Clés

    func testRotationSuspendsCollectionThenContinuesTheSameChain() async throws {
        let source = SourceFictive()
        let engine = moteur([source])
        try await activer(engine, .mac)
        try await engine.synchronize()
        let ancienne = try XCTUnwrap(try cles.currentKey())

        try await engine.rotateKey()
        source.events += (3..<5).map(Fixe.evenement)
        var status = try await engine.synchronize()
        XCTAssertFalse(status.recoveryConfirmed)
        XCTAssertEqual(status.lots.count, 1, "pas de collecte avec une clé dont le code n'est pas confirmé")
        let codes = try await engine.recoveryCodes()
        XCTAssertEqual(codes.count, 2, "l'ancienne clé reste récupérable")
        XCTAssertEqual(try RecoveryCode.decode(codes[1]), ancienne)
        do {
            try await engine.confirmRecovery(codes[1])
            XCTFail("l'ancien code ne confirme pas la nouvelle clé")
        } catch {}

        try await engine.confirmRecovery(codes[0])
        status = try await engine.synchronize()
        XCTAssertEqual(status.lots.map(\.sequence), [1, 2])
        XCTAssertNotEqual(status.lots[0].keyID, status.lots[1].keyID)
        let second = try ArchiveFormat.header(of: Data(contentsOf: lots.appendingPathComponent(status.lots[1].fileName)))
        XCTAssertEqual(ArchiveFormat.hex(second.previousDigest), status.lots[0].sha256, "une seule suite malgré le changement de clé")
        XCTAssertEqual(source.cursors.last, "3", "le curseur se relit avec l'ancienne clé")
        let relu = try ArchiveChain.restore(folder: lots, keys: cles, expected: status.lots)
        XCTAssertEqual(relu.flatMap(\.events), source.events)

        // Avec le seul nouveau code, les anciens lots ne se relisent pas : tous les codes se gardent.
        let nouvelleSeule = MemoryKeyStore()
        try nouvelleSeule.add(try RecoveryCode.decode(codes[0]))
        XCTAssertThrowsError(try ArchiveChain.restore(folder: lots, keys: nouvelleSeule)) {
            XCTAssertEqual($0 as? ArchiveError, .missingKey)
        }
    }

    func testLockedKeychainNeverRestartsASourceFromTheBeginning() async throws {
        let verrou = ClesVerrouillables()
        let source = SourceFictive()
        let engine = moteur([source], cles: verrou)
        try await activer(engine, .mac)
        try await engine.synchronize()
        source.events += (3..<5).map(Fixe.evenement)

        // Trousseau entièrement verrouillé : le passage échoue, rien n'est lu ni écrit.
        verrou.locked = true
        await refuse(.storage("Trousseau fictif verrouillé.")) { _ = try await engine.synchronize() }
        XCTAssertEqual(source.cursors.count, 1)

        // Seule la relecture d'une clé échoue : la source n'est pas relue depuis le début.
        verrou.locked = false
        verrou.lookupLocked = true
        var status = try await engine.synchronize()
        XCTAssertEqual(source.cursors.count, 1)
        XCTAssertEqual(status.lots.count, 1)
        XCTAssertEqual(status.coverageWarnings["essai"], "Couverture incomplète : Trousseau fictif verrouillé.")

        verrou.lookupLocked = false
        status = try await engine.synchronize()
        XCTAssertEqual(source.cursors, [nil, "3"])
        XCTAssertEqual(status.lots.count, 2)
        XCTAssertTrue(status.coverageWarnings.isEmpty)
    }

    func testSourceWhoseLastLotIsLostIsReadAgainWithoutLoss() async throws {
        let source = SourceFictive()
        let engine = moteur([source])
        try await activer(engine, .mac)
        var status = try await engine.synchronize()
        let premier = status.lots[0]
        try FileManager.default.moveItem(at: lots.appendingPathComponent(premier.fileName), to: root.appendingPathComponent("lot-perdu.gpar"))
        source.events += (3..<5).map(Fixe.evenement)

        status = try await engine.synchronize()
        XCTAssertEqual(source.cursors, [nil, nil])
        XCTAssertEqual(status.lots.map(\.sequence), [1, 2])
        XCTAssertTrue(status.coverageWarnings["essai"]?.contains("relue depuis le début") == true)
        let data = try Data(contentsOf: lots.appendingPathComponent(status.lots[1].fileName))
        XCTAssertEqual(ArchiveFormat.hex(try ArchiveFormat.header(of: data).previousDigest), premier.sha256,
                       "la suite reste rattachée au lot perdu")
        let key = try XCTUnwrap(try cles.currentKey())
        XCTAssertEqual(try ArchivePayload.decode(ArchiveFormat.open(data, key: key)).events, source.events, "tout est de nouveau archivé")

        // Le trou est dit clairement, et la relecture d'un échantillon est refusée tant qu'il existe.
        let report = try await engine.verify()
        XCTAssertTrue(report.problems.contains { $0.contains("rang 1 manque") }, "\(report.problems)")
        do {
            _ = try await engine.restoreSample()
            XCTFail("une archive trouée ne se dit pas restaurable")
        } catch {
            guard case ArchiveError.verification = error else { return XCTFail("\(error)") }
        }
        status = try await engine.synchronize()
        XCTAssertTrue(status.coverageWarnings.isEmpty)
        XCTAssertEqual(source.cursors.last, "5")
        XCTAssertEqual(status.lots.count, 2)
    }

    // MARK: Destinations

    func testDriveCopyThenMacReceiptLeadToArchived() async throws {
        let source = SourceFictive()
        let engine = moteur([source])
        try await activer(engine, .drive, .mac)
        var status = try await engine.synchronize()
        let lot = try XCTUnwrap(status.lots.first)
        XCTAssertEqual(status.state(of: lot), .verifiedDrive)
        XCTAssertEqual([status.pending(.drive), status.pending(.mac)], [0, 1])
        XCTAssertEqual(status.lastSuccess(.drive), horloge.now)
        XCTAssertNil(status.lastError(.drive))
        XCTAssertEqual(lot.drive.remoteIdentifier, "faux:\(lot.fileName)")
        XCTAssertEqual(drive.files[lot.fileName], try Data(contentsOf: lots.appendingPathComponent(lot.fileName)))

        // Reçu falsifié (autre empreinte) : ignoré.
        let recus = folder.appendingPathComponent(MacCopier.receiptsName)
        let faux = MacReceipts(receipts: [.init(batchID: lot.batchID, sequence: 1, fileName: lot.fileName, size: lot.size,
                                                sha256: String(repeating: "0", count: 64), verifiedAt: horloge.now)])
        try ArchiveJSON.encoder.encode(faux).write(to: recus)
        status = try await engine.synchronize()
        XCTAssertEqual(status.state(of: status.lots[0]), .verifiedDrive)

        // Le Mac tire le dossier, vérifie, copie et rend ses reçus.
        let mac = root.appendingPathComponent("mac", isDirectory: true)
        let plusTard = horloge.now.addingTimeInterval(3_600)
        let report = try await MacCopier.run(from: folder, to: mac, now: plusTard)
        XCTAssertEqual([report.copied, report.verified], [1, 1])
        XCTAssertTrue(report.failures.isEmpty, "\(report.failures)")
        try Data(contentsOf: mac.appendingPathComponent(MacCopier.receiptsName)).write(to: recus)
        status = try await engine.synchronize()
        XCTAssertEqual(status.state(of: status.lots[0]), .archived)
        XCTAssertEqual(status.pending(.mac), 0)
        XCTAssertEqual(status.lastSuccess(.mac), plusTard)

        // Chaque copie se restaure séparément : celle du faux Drive, celle du Mac.
        let depuisDrive = root.appendingPathComponent("depuis-drive", isDirectory: true)
        try FileManager.default.createDirectory(at: depuisDrive, withIntermediateDirectories: true)
        for (name, data) in drive.files { try data.write(to: depuisDrive.appendingPathComponent(name)) }
        for copie in [depuisDrive, mac] {
            XCTAssertEqual(try ArchiveChain.restore(folder: copie, keys: cles, expected: status.lots).flatMap(\.events), source.events)
        }
    }

    func testOfflineLotsAccumulateThenLeaveOnceEach() async throws {
        let source = SourceFictive()
        let engine = moteur([source])
        try await activer(engine, .drive)
        drive.offline = true
        var status = try await engine.synchronize()
        XCTAssertEqual(status.lastError(.drive), "Faux Drive hors ligne.")
        XCTAssertEqual(status.state(of: status.lots[0]), .waitingTransfer)
        XCTAssertEqual(status.lots[0].drive.attempts, 1)
        XCTAssertEqual(status.lots[0].drive.nextAttempt, horloge.now.addingTimeInterval(60))

        // Toujours hors ligne : la collecte continue, les lots s'accumulent.
        source.events += (3..<5).map(Fixe.evenement)
        status = try await engine.synchronize()
        XCTAssertEqual(status.pending(.drive), 2)
        XCTAssertEqual(status.lots.map(\.drive.attempts), [1, 1], "pas de nouvel essai avant l'échéance")
        XCTAssertEqual(status.lastError(.drive), "Faux Drive hors ligne.")

        // Le réseau revient. Avant l'échéance, un passage ordinaire attend encore.
        drive.offline = false
        status = try await engine.synchronize()
        XCTAssertEqual(status.pending(.drive), 2)
        XCTAssertEqual(drive.uploads, 0)
        XCTAssertNotNil(status.lastError(.drive))

        horloge.now += 61
        status = try await engine.synchronize()
        XCTAssertEqual(status.pending(.drive), 0)
        XCTAssertEqual(drive.uploads, 2)
        XCTAssertNil(status.lastError(.drive))
        XCTAssertEqual(drive.files.keys.sorted(), status.lots.map(\.fileName))
        XCTAssertEqual(status.lastSuccess(.drive), horloge.now)

        // Encore un passage : rien n'est renvoyé.
        try await engine.synchronize(ignoringDelays: true)
        XCTAssertEqual(drive.uploads, 2)
    }

    func testRetryDelayGrowsAndTheButtonDoesNotWait() async throws {
        let engine = moteur([SourceFictive()])
        try await activer(engine, .drive)
        drive.offline = true
        var status = try await engine.synchronize()
        XCTAssertEqual(status.lots[0].drive.nextAttempt, horloge.now.addingTimeInterval(60))
        status = try await engine.synchronize(ignoringDelays: true)
        XCTAssertEqual(status.lots[0].drive.attempts, 2)
        XCTAssertEqual(status.lots[0].drive.nextAttempt, horloge.now.addingTimeInterval(120))
        status = try await engine.synchronize(ignoringDelays: true)
        XCTAssertEqual(status.lots[0].drive.nextAttempt, horloge.now.addingTimeInterval(240))
        for _ in 0..<12 { status = try await engine.synchronize(ignoringDelays: true) }
        XCTAssertEqual(status.lots[0].drive.nextAttempt, horloge.now.addingTimeInterval(6 * 3_600), "six heures au plus")

        drive.offline = false
        status = try await engine.synchronize(ignoringDelays: true)
        XCTAssertEqual(status.state(of: status.lots[0]), .verifiedDrive)
        XCTAssertNil(status.lots[0].drive.nextAttempt)
    }

    func testInterruptedTransferResumesAfterARestart() async throws {
        let source = SourceFictive()
        let engine = moteur([source])
        try await activer(engine, .drive)
        drive.cutAfter = 10
        var status = try await engine.synchronize()
        let lot = status.lots[0]
        XCTAssertEqual(status.state(of: lot), .inProgress)
        XCTAssertEqual(lot.drive.session, "session-\(lot.fileName)", "la session est retenue avant l'envoi des données")
        XCTAssertEqual(drive.partial[lot.fileName]?.count, 10)
        XCTAssertEqual(status.lastError(.drive), "Connexion coupée.")

        // Redémarrage : un nouveau moteur reprend la file et la session, seule la fin est envoyée.
        let repris = moteur([source])
        status = try await repris.synchronize(ignoringDelays: true)
        XCTAssertEqual(status.state(of: status.lots[0]), .verifiedDrive)
        XCTAssertEqual(drive.bytesSent, lot.size)
        XCTAssertEqual(drive.uploads, 2)
        XCTAssertNil(status.lots[0].drive.session)
        XCTAssertEqual(drive.files[lot.fileName], try Data(contentsOf: lots.appendingPathComponent(lot.fileName)))
        XCTAssertEqual(status.lots.count, 1)
    }

    func testDifferingRemoteCopyIsQuarantinedThenReplaced() async throws {
        let engine = moteur([SourceFictive()])
        try await activer(engine, .drive)
        drive.corruptNext = true
        var status = try await engine.synchronize()
        let name = status.lots[0].fileName
        let local = try Data(contentsOf: lots.appendingPathComponent(name))
        XCTAssertEqual(status.pending(.drive), 1)
        XCTAssertNil(drive.files[name])
        XCTAssertNotNil(drive.quarantined[name], "la copie abîmée est mise à part, pas effacée")
        XCTAssertNotEqual(drive.quarantined[name], local)
        XCTAssertEqual(status.state(of: status.lots[0]), .waitingTransfer)
        XCTAssertTrue(status.lastError(.drive)?.contains("quarantaine") == true)

        // Un fichier différent déjà présent sous ce nom est lui aussi mis à part avant l'envoi.
        drive.files[name] = Data("autre fichier fictif".utf8)
        status = try await engine.synchronize(ignoringDelays: true)
        XCTAssertEqual(status.pending(.drive), 0)
        XCTAssertEqual(drive.quarantined[name], Data("autre fichier fictif".utf8))
        XCTAssertEqual(drive.files[name], local)
    }

    func testDamagedLocalLotIsKeptAndNeverSent() async throws {
        let source = SourceFictive()
        let engine = moteur([source])
        try await activer(engine, .drive)
        drive.offline = true
        var status = try await engine.synchronize()
        let premier = status.lots[0]
        let url = lots.appendingPathComponent(premier.fileName)
        var data = try Data(contentsOf: url)
        data[data.count - 1] ^= 1
        try data.write(to: url)

        drive.offline = false
        status = try await engine.synchronize(ignoringDelays: true)
        XCTAssertNil(drive.files[premier.fileName], "un lot abîmé ne part jamais")
        XCTAssertTrue(status.lastError(.drive)?.contains("abîmé") == true)
        XCTAssertEqual(try Data(contentsOf: url), data, "le lot abîmé est conservé tel quel")
        // Son contenu n'est pas perdu : la source est relue et archivée dans un nouveau lot, qui part.
        XCTAssertEqual(status.lots.count, 2)
        XCTAssertEqual(Array(drive.files.keys), [status.lots[1].fileName])
        let report = try await engine.verify()
        XCTAssertFalse(report.isIntact)
        XCTAssertEqual(report.intactThrough, 0)
    }

    func testFullDestinationKeepsTheLotAndSaysWhy() async throws {
        let engine = moteur([SourceFictive()])
        try await activer(engine, .drive)
        drive.full = true
        var status = try await engine.synchronize()
        XCTAssertEqual(status.lastError(.drive), "Faux Drive : espace insuffisant.")
        XCTAssertEqual(status.state(of: status.lots[0]), .waitingTransfer)
        XCTAssertEqual(lotFiles(lots).count, 1)
        drive.full = false
        horloge.now += 61
        status = try await engine.synchronize()
        XCTAssertEqual(status.state(of: status.lots[0]), .verifiedDrive)
        XCTAssertNil(status.lastError(.drive))
    }

    // MARK: File d'attente et manifeste

    func testUnreadableQueueIsNeverOverwritten() async throws {
        let engine = moteur([SourceFictive()])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zeros = String(repeating: "0", count: 32)
        func ligne(_ sequence: Int, _ fileName: String) -> ArchiveLot {
            ArchiveLot(sequence: sequence, batchID: zeros, source: "essai", fileName: fileName, createdAt: Fixe.t0,
                       periodStart: Fixe.t0, periodEnd: Fixe.t0, size: 1, sha256: zeros + zeros, keyID: zeros)
        }
        var horsDossier = ArchiveState(), troue = ArchiveState()
        horsDossier.lots = [ligne(1, "../../ailleurs.gpar")]
        troue.lots = [ligne(2, ArchiveLot.fileName(sequence: 2, source: "essai", batchID: ArchiveBatchID(Data(count: 16))))]
        let contenus = [Data("pas du JSON".utf8), Data(#"{"version":99}"#.utf8),
                        try ArchiveJSON.encoder.encode(horsDossier), try ArchiveJSON.encoder.encode(troue)]
        let refus = ArchiveError.storage("La file d'archivage est illisible : elle est conservée sans modification.")
        for contenu in contenus {
            try contenu.write(to: etatURL)
            await refuse(refus) { _ = try await engine.status() }
            await refuse(refus) { _ = try await engine.synchronize() }
            await refuse(refus) { try await engine.setEnabled(.mac, false) }
            await refuse(refus) { _ = try await engine.test(.drive) }
            await refuse(refus) { _ = try await engine.verify() }
            XCTAssertEqual(try Data(contentsOf: etatURL), contenu)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["etat.json"])
    }

    /// Le manifeste ne contient ni contenu, ni curseur, ni clé : identifiant, rang, dates, taille, empreinte, état.
    func testQueueFileHoldsNoContentNoCursorAndNoKey() async throws {
        let records = (0..<4).map(Fixe.evenement)
        let engine = moteur([JournalSource(id: "alertes") { records }])
        try await activer(engine, .drive, .mac)
        try await engine.synchronize()
        let texte = try String(contentsOf: etatURL, encoding: .utf8)

        let payload = try XCTUnwrap(try ArchiveChain.restore(folder: lots, keys: cles).first)
        let empreintes = try XCTUnwrap(payload.cursor).split(separator: " ")
        XCTAssertEqual(empreintes.count, 4)
        for empreinte in empreintes { XCTAssertFalse(texte.contains(empreinte), "curseur dans la file") }
        for interdit in ["fictif", "Essai", "accents", "titre", "texte", "message"] {
            XCTAssertFalse(texte.contains(interdit), interdit)
        }
        let key = try XCTUnwrap(try cles.currentKey())
        let octets = key.withUnsafeBytes { Data($0) }
        let code = RecoveryCode.encode(key)
        for secret in [ArchiveFormat.hex(octets), octets.base64EncodedString(), code, code.replacingOccurrences(of: " ", with: "")] {
            XCTAssertFalse(texte.contains(secret), "clé dans la file")
        }

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(texte.utf8)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["confirmedKeyID", "enabled", "lastError", "lastSuccess", "lots", "tested", "version", "warnings"])
        let ligne = try XCTUnwrap((json["lots"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(ligne.keys), ["batchID", "createdAt", "drive", "fileName", "formatVersion", "keyID", "mac", "periodEnd",
                                         "periodStart", "sequence", "sha256", "size", "source"])

        // Aucun fichier du dossier d'archive ne contient de texte clair.
        let files = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
        for file in files where !file.hasDirectoryPath {
            XCTAssertNil(try Data(contentsOf: file).range(of: Data("fictif".utf8)), file.lastPathComponent)
        }
    }

    /// Règle de rétention seulement : aucun code de purge n'existe dans cette version.
    func testNothingIsPurgeableUnlessEveryConditionHolds() throws {
        var lot = ArchiveLot(sequence: 1, batchID: "00", source: "essai", fileName: "x", createdAt: Fixe.t0, periodStart: Fixe.t0,
                             periodEnd: Fixe.t0, size: 1, sha256: "", keyID: "")
        let tard = try XCTUnwrap(Calendar(identifier: .gregorian).date(byAdding: .month, value: 5, to: Fixe.t0))
        let tous = Set(ArchiveDestinationID.allCases)
        func purgeable(now: Date? = nil, proven: Bool = true, enabled: Set<ArchiveDestinationID>? = nil) -> Bool {
            ArchiveRetention.eligibleForPurge(lot, now: now ?? tard, restoreProven: proven, enabled: enabled ?? tous)
        }
        XCTAssertFalse(purgeable(), "aucune copie vérifiée")
        lot.drive.verifiedAt = Fixe.t0
        XCTAssertFalse(purgeable(), "copie Mac manquante")
        lot.mac.verifiedAt = Fixe.t0
        XCTAssertTrue(purgeable())
        XCTAssertFalse(purgeable(proven: false), "restauration non prouvée")
        XCTAssertFalse(purgeable(enabled: [.drive]), "une seule destination : purge suspendue")
        XCTAssertFalse(purgeable(now: Fixe.t0.addingTimeInterval(100 * 86_400)), "moins de quatre mois")
    }
}
