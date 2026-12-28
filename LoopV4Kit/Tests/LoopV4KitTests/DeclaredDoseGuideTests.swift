import XCTest
@testable import LoopV4Kit

/// V104 : guide pour retirer à la main une dose déclarée peut-être comptée deux fois. Valeurs fictives.
final class DeclaredDoseGuideTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    // 06/12/2026 13:00 à Paris ; dose à 12:00.
    private let now = Date(timeIntervalSince1970: 1_796_558_400)
    private var time: Date { now.addingTimeInterval(-3600) }
    private var ledger: DeclaredRemovalLedger!

    override func setUp() {
        let defaults = UserDefaults(suiteName: "DeclaredDoseGuideTests")!
        defaults.removePersistentDomain(forName: "DeclaredDoseGuideTests")
        ledger = DeclaredRemovalLedger(defaults: defaults)
    }

    private func entry(_ id: String = "b1", declared: Bool = true, pumpProgrammed: Bool? = nil,
                       simulator: Bool? = nil, removed: Date? = nil) -> InsulinLogEntry {
        InsulinLogEntry(id: id, date: time, kind: .bolus, units: 5, declared: declared, removedFromLoop: removed,
                        simulator: simulator, pumpProgrammed: pumpProgrammed)
    }

    private func fail(_ id: String, times: Int = DeclaredRemovalLedger.maxAttempts) {
        for _ in 0..<times { _ = ledger.recordFailure(id, entryDate: time, now: now) }
    }

    private func pending(_ entries: [InsulinLogEntry], at date: Date? = nil) -> [String] {
        DeclaredDoseGuide.pending(entries: entries, ledger: ledger, now: date ?? now).map(\.id)
    }

    func testTexteDuGuide() {
        let guide = DeclaredDoseGuide(entry: entry())
        XCTAssertEqual(guide.alertText(timeZone: paris),
                       "La dose déclarée de 5 U (12:00) est peut-être comptée deux fois. Ouvre ☰, Log : le guide est en haut de l'écran.")
        let steps = guide.steps(timeZone: paris)
        XCTAssertEqual(steps.count, 7)
        XCTAssertTrue(steps[0].contains("« ✅ Injecté » de 5 U vers 12:00"))
        XCTAssertTrue(steps[0].contains("au stylo, arrête ici"), "la mise en garde vient avant toute étape de suppression")
        XCTAssertTrue(steps[2].contains("« Bolus de 5 U » à 12:00, marquée « 🖊 Déclaré »"))
        XCTAssertTrue(steps[3].contains("« Supprimer », puis valide avec Face ID"))
        XCTAssertTrue(steps[4].contains("« Effacée dans Loop le »"))
        XCTAssertTrue(steps[6].contains("« Insuline ne venant pas de la pompe »"))
        XCTAssertTrue(guide.warning.contains("ne supprime pas"))
        XCTAssertTrue(guide.warning.contains("trop d'insuline"))
        XCTAssertEqual(guide.deadlineText(timeZone: paris), "À faire avant le 07/12 à 08:00 (20 h après la dose).")
    }

    /// Les libellés cités par le guide sont ceux du Log.
    func testLibellesDuLog() {
        XCTAssertEqual(InsulinLogRow.Delivery.declared.label, "🖊 Déclaré")
        XCTAssertEqual(InsulinLogRow.Delivery.injected.label, "✅ Injecté")
        let row = InsulinLogRow.make(entries: [entry(removed: now)], actions: [])[0]
        XCTAssertTrue(row.detail.hasPrefix("Effacée dans Loop le "))
    }

    func testSeulementApresTroisEchecs() {
        XCTAssertEqual(pending([entry()]), [])
        fail("b1", times: 2)
        XCTAssertEqual(pending([entry()]), [])
        fail("b1", times: 1)
        XCTAssertEqual(pending([entry()]), ["b1"])
    }

    func testDoseRegleeSansEchecNEstPasProposee() {
        ledger.settle("b1", entryDate: time, now: now)
        XCTAssertEqual(pending([entry()]), [])
    }

    func testDisparaitApresSuppressionEtApres20h() {
        fail("b1")
        XCTAssertEqual(pending([entry(removed: now)]), [])
        let limit = time.addingTimeInterval(InsulinLogRow.bolusDeletionWindow)
        XCTAssertEqual(pending([entry()], at: limit.addingTimeInterval(-60)), ["b1"])
        XCTAssertEqual(pending([entry()], at: limit), [])
    }

    func testDoseDeLaPompeJamaisProposee() {
        fail("b1")
        XCTAssertEqual(pending([entry(declared: false)]), [])
        XCTAssertEqual(pending([entry(pumpProgrammed: true)]), [])
        XCTAssertEqual(pending([entry(simulator: true)]), [])
    }

    /// Registre au format V103 (clé et champs inchangés) : relu, rien n'est ajouté.
    func testRegistreV103Relu() {
        let defaults = UserDefaults(suiteName: "DeclaredDoseGuideV103")!
        defaults.removePersistentDomain(forName: "DeclaredDoseGuideV103")
        let old = #"{"b1":{"entryDate":0,"failures":3,"settled":true},"b2":{"entryDate":0,"failures":0,"settled":true}}"#
        defaults.set(Data(old.utf8), forKey: "loopv4.declaredRemovalLedger")
        let ledger = DeclaredRemovalLedger(defaults: defaults)
        XCTAssertTrue(ledger.hasGivenUp("b1"))
        XCTAssertFalse(ledger.hasGivenUp("b2"))
        XCTAssertTrue(ledger.isSettled("b2"))
    }

    /// La section du Log disparaît quand Loop n'a plus la dose (le journal la marque « effacée »).
    @MainActor
    func testSectionDisparaitQuandLoopNAPlusLaDose() {
        let log = InsulinLog(fileURL: nil, actions: LoopActionLog(fileURL: nil))
        log.merge([entry()], windowStart: now.addingTimeInterval(-7200), now: now)
        fail("b1")
        let model = InsulinLogViewModel(log: log, actions: LoopActionLog(fileURL: nil), ledger: ledger)
        model.reload(now: now)
        XCTAssertEqual(model.stuckDoses.map(\.id), ["b1"])
        log.merge([], windowStart: now.addingTimeInterval(-7200), now: now)
        model.reload(now: now)
        XCTAssertEqual(model.stuckDoses, [])
    }

    /// Le bouton de la section passe par Face ID (indisponible sur le Mac : refusé, rien n'est retiré). Dose récente à
    /// l'horloge du Mac : le refus vient bien de l'identification, pas de l'âge.
    @MainActor
    func testSansIdentificationRienNEstRetire() async {
        let real = Date()
        let recent = InsulinLogEntry(id: "r1", date: real.addingTimeInterval(-600), kind: .bolus, units: 5, declared: true)
        let log = InsulinLog(fileURL: nil, actions: LoopActionLog(fileURL: nil))
        log.merge([recent], windowStart: real.addingTimeInterval(-7200), now: real)
        for _ in 0..<3 { _ = ledger.recordFailure("r1", entryDate: recent.date, now: real) }
        let model = InsulinLogViewModel(log: log, actions: LoopActionLog(fileURL: nil), ledger: ledger)
        model.reload()
        let previous = InsulinLogViewModel.removeDeclaredBolus
        var calls = 0
        InsulinLogViewModel.removeDeclaredBolus = { _ in calls += 1; return .removed }
        defer { InsulinLogViewModel.removeDeclaredBolus = previous }
        let answer = await model.removeStuckDose(model.stuckDoses[0])
        XCTAssertEqual(answer, "Rien n'est supprimé : identification annulée.")
        XCTAssertEqual(calls, 0)
    }
}
