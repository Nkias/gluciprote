import XCTest
@testable import LoopV4Kit

final class RemainderReserveLedgerTests: XCTestCase {
    private func ledger() -> RemainderReserveLedger {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rrl-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return RemainderReserveLedger(directory: dir)
    }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testInFlightRemainderIsCountedOnceEvenIfObservedTwice() {
        let l = ledger(); let id = UUID()
        l.observePending(id: id, units: 2.5, since: t0)
        l.observePending(id: id, units: 2.5, since: t0)
        XCTAssertEqual(l.units, 2.5, accuracy: 1e-9)
    }

    func testUnknownOrZeroUnitsIgnored() {
        let l = ledger()
        l.observePending(id: UUID(), units: nil, since: t0)
        l.observePending(id: UUID(), units: 0, since: t0)
        XCTAssertEqual(l.units, 0)
    }

    func testNotSentRemovesReserve() {
        let l = ledger(); let id = UUID()
        l.observePending(id: id, units: 2, since: t0)
        l.resolve(id: id, units: 2, since: t0, result: .notSent)
        XCTAssertEqual(l.units, 0)
    }

    func testDeliveredStaysUntilJournalShowsBolusThenNoDoubleCount() {
        let l = ledger(); let id = UUID()
        l.observePending(id: id, units: 2, since: t0)
        l.resolve(id: id, units: 2, since: t0, result: .delivered)
        l.observeBoluses([])
        XCTAssertEqual(l.units, 2, accuracy: 1e-9, "livré mais absent du journal : toujours compté")
        l.observeBoluses([InjectedBolus(date: t0.addingTimeInterval(20), units: 2, automatic: true)])
        XCTAssertEqual(l.units, 0, accuracy: 1e-9, "confirmé par le journal : retiré, jamais doublé")
    }

    func testDeliveredIgnoresOlderOrDifferentBolus() {
        let l = ledger(); let id = UUID()
        l.resolve(id: id, units: 2, since: t0, result: .delivered)
        l.observeBoluses([InjectedBolus(date: t0.addingTimeInterval(-3600), units: 2, automatic: false),
                          InjectedBolus(date: t0.addingTimeInterval(10), units: 1, automatic: false)])
        XCTAssertEqual(l.units, 2, accuracy: 1e-9)
    }

    func testOneBolusClearsOnlyOneReserve() {
        let l = ledger()
        l.resolve(id: UUID(), units: 2, since: t0, result: .delivered)
        l.resolve(id: UUID(), units: 2, since: t0.addingTimeInterval(3600), result: .delivered)
        l.observeBoluses([InjectedBolus(date: t0.addingTimeInterval(5), units: 2, automatic: true)])
        XCTAssertEqual(l.units, 2, accuracy: 1e-9)
        l.observeBoluses([InjectedBolus(date: t0.addingTimeInterval(5), units: 2, automatic: true)])
        XCTAssertEqual(l.units, 2, accuracy: 1e-9)
    }

    // GLUCIPROTE: un bolus manuel de même dose ne retire pas la réserve du reste livré.
    func testManualBolusOfSameDoseDoesNotClearReserve() {
        let l = ledger()
        l.resolve(id: UUID(), units: 2, since: t0, result: .delivered)
        l.observeBoluses([InjectedBolus(date: t0.addingTimeInterval(5), units: 2, automatic: false)])
        XCTAssertEqual(l.units, 2, accuracy: 1e-9)
    }

    // GLUCIPROTE: deux bolus candidats de même dose : attribution impossible, la réserve est gardée.
    func testAmbiguousCandidatesKeepReserve() {
        let l = ledger()
        l.resolve(id: UUID(), units: 2, since: t0, result: .delivered)
        l.observeBoluses([InjectedBolus(date: t0.addingTimeInterval(5), units: 2, automatic: true),
                          InjectedBolus(date: t0.addingTimeInterval(60), units: 2, automatic: false)])
        XCTAssertEqual(l.units, 2, accuracy: 1e-9)
    }

    // GLUCIPROTE: un bolus hors de la fenêtre étroite ne retire rien.
    func testBolusOutsideWindowKeepsReserve() {
        let l = ledger()
        l.resolve(id: UUID(), units: 2, since: t0, result: .delivered)
        l.observeBoluses([InjectedBolus(date: t0.addingTimeInterval(1800), units: 2, automatic: true)])
        XCTAssertEqual(l.units, 2, accuracy: 1e-9)
    }

    // GLUCIPROTE: rapprochement légitime : un seul bolus automatique de même dose, retiré une seule fois.
    func testLegitimateMatchClearsOnce() {
        let l = ledger()
        l.resolve(id: UUID(), units: 2, since: t0, result: .delivered)
        let b = [InjectedBolus(date: t0.addingTimeInterval(20), units: 2, automatic: true)]
        l.observeBoluses(b)
        XCTAssertEqual(l.units, 0, accuracy: 1e-9)
        l.observeBoluses(b)
        XCTAssertEqual(l.units, 0, accuracy: 1e-9)
    }

    func testUnreadableFileLeavesTraceAndNoReserve() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rrl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("pas du json".utf8).write(to: dir.appendingPathComponent("remainder-reserves.json"))
        let l = RemainderReserveLedger(directory: dir)
        XCTAssertEqual(l.units, 0, accuracy: 1e-9)
        XCTAssertEqual(l.takeFaultNotes().count, 1)
        XCTAssertTrue(l.takeFaultNotes().isEmpty)
    }

    func testWriteFailureLeavesTrace() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rrl-absent-\(UUID().uuidString)")
        let l = RemainderReserveLedger(directory: dir)   // dossier inexistant : l'écriture échoue
        l.observePending(id: UUID(), units: 1, since: t0)
        // GLUCIPROTE: l'envoi est refusé, donc la réserve non enregistrée n'est pas gardée en mémoire.
        XCTAssertEqual(l.units, 0, accuracy: 1e-9)
        XCTAssertEqual(l.takeFaultNotes().count, 1)
    }

    func testUncertainKeptSixHoursNotClearedByJournal() {
        let l = ledger(); let id = UUID()
        l.observePending(id: id, units: 2, since: t0)
        l.resolve(id: id, units: 2, since: t0, result: .uncertain)
        l.observeBoluses([InjectedBolus(date: t0.addingTimeInterval(5), units: 2, automatic: false)])
        XCTAssertEqual(l.units, 2, accuracy: 1e-9)
        l.expire(now: t0.addingTimeInterval(6 * 3600 - 1))
        XCTAssertEqual(l.units, 2, accuracy: 1e-9)
        l.expire(now: t0.addingTimeInterval(6 * 3600 + 1))
        XCTAssertEqual(l.units, 0)
    }

    func testInFlightNotClearedByJournalAndDeliveredUnseenStaysSixHoursWithOneLogLine() {
        let l = ledger(); let a = UUID(); let b = UUID()
        l.observePending(id: a, units: 1, since: t0)
        l.observeBoluses([InjectedBolus(date: t0.addingTimeInterval(5), units: 1, automatic: false)])
        XCTAssertEqual(l.units, 1, accuracy: 1e-9)
        l.resolve(id: b, units: 3, since: t0, result: .delivered)
        XCTAssertEqual(l.expire(now: t0.addingTimeInterval(31 * 60)), ["reste livré non vu dans l'historique des bolus"])
        XCTAssertEqual(l.expire(now: t0.addingTimeInterval(40 * 60)), [], "une seule ligne de journal")
        XCTAssertEqual(l.units, 4, accuracy: 1e-9, "livré non vu : toujours compté à 31 min")
        l.expire(now: t0.addingTimeInterval(6 * 3600 + 1))
        XCTAssertEqual(l.units, 0, accuracy: 1e-9)
    }

    func testResolveWithoutPriorObservationCreatesReserveAndPersists() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rrl-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let l = RemainderReserveLedger(directory: dir)
        l.resolve(id: UUID(), units: 1.5, since: t0, result: .uncertain)
        XCTAssertEqual(RemainderReserveLedger(directory: dir).units, 1.5, accuracy: 1e-9)
    }

    // GLUCIPROTE: échec fermé : un répertoire non inscriptible doit être signalé à l'appelant.
    func testObservePendingReturnsFalseWhenDirectoryNotWritable() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rrl-absent-\(UUID().uuidString)")
        let l = RemainderReserveLedger(directory: dir)
        XCTAssertFalse(l.observePending(id: UUID(), units: 1, since: t0))
    }

    // GLUCIPROTE: après un échec d'écriture, rien n'est gardé en mémoire : un second appel échoue encore, puis réussit une fois
    // le répertoire créé (jamais de vrai périmé sur la foi d'une réserve non enregistrée).
    func testObservePendingFailureLeavesNothingInMemoryAndSecondCallRetries() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rrl-retry-\(UUID().uuidString)")
        let l = RemainderReserveLedger(directory: dir); let id = UUID()
        XCTAssertFalse(l.observePending(id: id, units: 1, since: t0))
        XCTAssertTrue(l.all.isEmpty)
        XCTAssertEqual(l.units, 0, accuracy: 1e-9)
        XCTAssertFalse(l.observePending(id: id, units: 1, since: t0), "second appel : pas de faux succès")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertTrue(l.observePending(id: id, units: 1, since: t0))
        XCTAssertEqual(RemainderReserveLedger(directory: dir).all.map(\.id), [id])
    }

    func testObservePendingReturnsTrueWhenPersistedAndWhenAlreadyPresent() {
        let l = ledger(); let id = UUID()
        XCTAssertTrue(l.observePending(id: id, units: 1, since: t0))
        XCTAssertTrue(l.observePending(id: id, units: 1, since: t0), "idempotent : considéré comme persisté")
    }

    func testRestartAfterSuccessfulPersistFindsReserve() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rrl-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id = UUID()
        XCTAssertTrue(RemainderReserveLedger(directory: dir).observePending(id: id, units: 1.5, since: t0))
        let reloaded = RemainderReserveLedger(directory: dir)
        XCTAssertEqual(reloaded.all.map(\.id), [id])
        XCTAssertEqual(reloaded.units, 1.5, accuracy: 1e-9)
    }

    // Limite acceptée sous réserve de décision de conception : aucune identité ne relie le bolus du journal à l'envoi, donc un
    // unique bolus automatique étranger de même dose dans la fenêtre retire la réserve livrée.
    func testKnownLimitSingleForeignAutomaticBolusOfSameDoseRemovesDeliveredReserve() {
        let l = ledger(); let id = UUID()
        l.observePending(id: id, units: 2, since: t0)
        l.resolve(id: id, units: 2, since: t0, result: .delivered)
        l.observeBoluses([InjectedBolus(date: t0.addingTimeInterval(120), units: 2, automatic: true)])
        XCTAssertEqual(l.units, 0, accuracy: 1e-9, "limite connue documentée, pas un comportement souhaité")
    }

    /// (V104) Fichier illisible : copie de côté avant que le registre réécrive.
    func testUnreadableRegistryIsCopiedAsideBeforeRewrite() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rrl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let original = Data("abîmé".utf8)
        try original.write(to: dir.appendingPathComponent("remainder-reserves.json"))
        let l = RemainderReserveLedger(directory: dir)
        XCTAssertEqual(l.takeFaultNotes().count, 1)
        XCTAssertTrue(l.observePending(id: UUID(), units: 1, since: t0))
        let copies = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("remainder-reserves.illisible-") }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(try XCTUnwrap(copies.first))), original)
    }
}
