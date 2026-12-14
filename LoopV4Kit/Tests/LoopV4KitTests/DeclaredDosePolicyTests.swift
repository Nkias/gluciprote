import XCTest
@testable import LoopV4Kit

final class DeclaredDosePolicyTests: XCTestCase {
    // Instant de référence fixe ; le doublon de 6,9 U du bug date de 2 h 12 plus tôt.
    private let now = Date(timeIntervalSince1970: 1_796_558_400)
    private var bolusTime: Date { now.addingTimeInterval(-(2 * 3600 + 12 * 60)) }
    private var since: Date { now.addingTimeInterval(-6 * 3600) }

    private func bolus(_ id: String = "b1", at date: Date? = nil, declared: Bool = true, removed: Date? = nil,
                       simulator: Bool? = nil, pumpProgrammed: Bool? = nil) -> InsulinLogEntry {
        InsulinLogEntry(id: id, date: date ?? bolusTime, kind: .bolus, units: 6.9, declared: declared,
                        removedFromLoop: removed, simulator: simulator, pumpProgrammed: pumpProgrammed)
    }

    private func remove(_ entries: [InsulinLogEntry], gluciprote: Bool = true, since: Date? = nil) -> [String] {
        DeclaredDosePolicy.bolusesToRemoveFromLoop(entries: entries, pilotedByGluciprote: gluciprote,
                                                   pilotedSince: since ?? self.since, now: now)
    }

    func testDoublonDeclareSousPilotageGluciproteEstRetire() {
        XCTAssertEqual(remove([bolus()]), ["b1"])
    }

    func testMemeDoseSousPilotagePDMEstGardee() {
        XCTAssertEqual(remove([bolus()], gluciprote: false), [])
    }

    func testDoseDeclareeAvantLePilotageEstGardee() {
        XCTAssertEqual(remove([bolus(at: since.addingTimeInterval(-60))]), [])
        XCTAssertEqual(remove([bolus(at: since)]), [])
    }

    func testPilotedSinceInconnuNeRetireRien() {
        let ids = DeclaredDosePolicy.bolusesToRemoveFromLoop(entries: [bolus()], pilotedByGluciprote: true,
                                                             pilotedSince: nil, now: now)
        XCTAssertEqual(ids, [])
    }

    func testDoseDePlusDe20hEstGardee() {
        let old = now.addingTimeInterval(-InsulinLogRow.bolusDeletionWindow - 60)
        XCTAssertEqual(remove([bolus(at: old)], since: old.addingTimeInterval(-3600)), [])
        let exactly = now.addingTimeInterval(-InsulinLogRow.bolusDeletionWindow)
        XCTAssertEqual(remove([bolus(at: exactly)], since: exactly.addingTimeInterval(-3600)), [])
    }

    func testDoseDejaRetireeEstAbsente() {
        XCTAssertEqual(remove([bolus(removed: now.addingTimeInterval(-60))]), [])
    }

    func testCoupureDeBasaleDeclareeEstAbsente() {
        let cut = InsulinLogEntry(id: "s1", date: bolusTime, end: bolusTime.addingTimeInterval(3600), kind: .suspend,
                                  declared: true)
        let temp = InsulinLogEntry(id: "t1", date: bolusTime, end: bolusTime.addingTimeInterval(1800), kind: .tempBasal,
                                   rate: 0.5, declared: true)
        XCTAssertEqual(remove([cut, temp]), [])
    }

    func testBolusEnvoyeParLoopEtSimulateurSontGardes() {
        XCTAssertEqual(remove([bolus("auto", declared: false), bolus("sim", simulator: true)]), [])
    }

    func testSeulsLesBonsBolusSontRetires() {
        let entries = [bolus("a"), bolus("b", declared: false), bolus("c", at: since.addingTimeInterval(-60))]
        XCTAssertEqual(remove(entries), ["a"])
    }

    func testTexteDAvertissement() {
        XCTAssertEqual(DeclaredDosePolicy.warningText,
                       "Cette dose n'est pas comptée : la pompe est pilotée par Gluciprote. Si tu t'es injecté au stylo, passe la pompe en mode PDM puis déclare à nouveau la dose.")
    }

    /// Bolus programmé sur le PDM ou la pompe : injecté par la pompe, jamais retiré (ni alerte), même noté « déclaré ».
    func testBolusProgrammeSurLaPompeEstGarde() {
        XCTAssertEqual(remove([bolus("pdm", pumpProgrammed: true), bolus("stylo")]), ["stylo"])
    }

    /// La règle ne retire rien quand l'appelant dit que Gluciprote ne pilote pas une vraie pompe (simulateur,
    /// sans pompe, données anciennes : `pilotedByGluciprote` faux).
    func testSansVraiePompeRienNEstRetire() {
        XCTAssertEqual(remove([bolus()], gluciprote: false), [])
    }

    func testPumpProgrammedSurvitAuJournalEtAuxAnciennesEntrees() throws {
        let entry = bolus("pdm", pumpProgrammed: true)
        let decoded = try JSONDecoder().decode(InsulinLogEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(decoded.pumpProgrammed, true)
        let old = #"{"id":"x","date":0,"kind":"bolus","declared":true,"automatic":false}"#
        XCTAssertNil(try JSONDecoder().decode(InsulinLogEntry.self, from: Data(old.utf8)).pumpProgrammed)
    }

    // MARK: Mémoire des retraits

    func testLedgerGardeLesEssaisEntreLesRelancements() {
        let defaults = UserDefaults(suiteName: "DeclaredRemovalLedgerTests")!
        defaults.removePersistentDomain(forName: "DeclaredRemovalLedgerTests")
        var ledger = DeclaredRemovalLedger(defaults: defaults)
        XCTAssertFalse(ledger.isSettled("b1"))
        XCTAssertEqual(ledger.recordFailure("b1", entryDate: bolusTime, now: now).final, false)
        ledger = DeclaredRemovalLedger(defaults: defaults)   // relancement de l'app
        XCTAssertEqual(ledger.recordFailure("b1", entryDate: bolusTime, now: now).count, 2)
        let last = ledger.recordFailure("b1", entryDate: bolusTime, now: now)
        XCTAssertEqual(last.count, 3)
        XCTAssertTrue(last.final)
        XCTAssertTrue(DeclaredRemovalLedger(defaults: defaults).isSettled("b1"))
        ledger.settle("b2", entryDate: bolusTime, now: now)
        XCTAssertTrue(ledger.isSettled("b2"))
    }

    func testLedgerPurgeLesVieillesDoses() {
        let defaults = UserDefaults(suiteName: "DeclaredRemovalLedgerPurge")!
        defaults.removePersistentDomain(forName: "DeclaredRemovalLedgerPurge")
        let ledger = DeclaredRemovalLedger(defaults: defaults)
        ledger.settle("old", entryDate: now.addingTimeInterval(-30 * 3600), now: now.addingTimeInterval(-29 * 3600))
        ledger.settle("new", entryDate: bolusTime, now: now)
        XCTAssertFalse(ledger.isSettled("old"))
        XCTAssertTrue(ledger.isSettled("new"))
    }
}
