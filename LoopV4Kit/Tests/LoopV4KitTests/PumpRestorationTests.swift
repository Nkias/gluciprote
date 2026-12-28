import XCTest
@testable import LoopV4Kit

/// V106, lot L : rétablissement d'un bolus que la vérification de la pompe avait remis à 0 U sans ligne de pompe.
/// Toutes les données sont fictives : six entrées de la même forme que celles à rétablir, jamais un relevé réel.
final class PumpRestorationTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    /// Entrée de la forme à rétablir : bolus, « moins », confirmation demandée, corrigée à 0 U, sans ligne de pompe.
    private func zeroed(_ dose: String, start: Date, units: Double) -> PumpCheckEntry {
        let d = PumpCheckDiscrepancy(id: "loop-" + dose, kind: .bolus, direction: .less, start: start, loopUnits: units,
                                     pumpUnits: 0, loopDoseID: dose, patchId: 7)
        let detected = start.addingTimeInterval(48 * 3600 + 5)
        return PumpCheckEntry(discrepancy: d, detectedAt: detected, action: .askConfirmation, status: .corrected,
                              noticeText: "ancien", deliverAt: detected, notifiedAt: detected,
                              confirmedAt: detected.addingTimeInterval(600), appliedAt: detected.addingTimeInterval(601),
                              correctionIDs: [dose])
    }

    private func pumpBolus(patch: Int = 7, sequence: Int, start: Date, delivered: Double, programmed: Double? = nil,
                           offset: Double? = 0, extended: Double = 0) -> PumpRecord {
        PumpRecord(patchId: patch, sequence: sequence, type: 1, readAt: start.addingTimeInterval(300), clockOffset: offset,
                   bolus: PumpBolus(start: start, bolusType: 1, wizard: false, cause: 0,
                                    programmed: programmed ?? delivered, delivered: delivered, extendedProgrammed: extended,
                                    extendedMinutes: extended > 0 ? 30 : 0, extendedDelivered: extended))
    }

    private var noon: Date { date("2026-11-03T12:30:00+01:00") }

    /// Six bolus fictifs sur six jours : la pompe a un seul bolus concordant pour chacun, à moins de 3 s.
    private var six: [(dose: String, start: Date, units: Double)] {
        [("a1", 1.5), ("b2", 2), ("c3", 2.5), ("d4", 3), ("e5", 0.8), ("f6", 4.2)].enumerated().map { index, item in
            (item.0, noon.addingTimeInterval(Double(index) * 86_400 + Double(index) * 977), item.1)
        }
    }

    private func refusal(_ entry: PumpCheckEntry, records: [PumpRecord], lines: [InsulinLogEntry] = [],
                         journal: [PumpCheckEntry] = []) -> PumpRestorationRefusal? {
        if case .refused(let reason) = PumpRestorationPolicy.verdict(entry, records: records, lines: lines, journal: journal) {
            return reason
        }
        return nil
    }

    private func plan(_ entry: PumpCheckEntry, records: [PumpRecord], lines: [InsulinLogEntry] = [],
                      journal: [PumpCheckEntry] = []) -> PumpRestorationPlan? {
        PumpRestorationPolicy.plan(entry, records: records, lines: lines, journal: journal)
    }

    // MARK: - Les six entrées de même forme

    func testSixEntriesOfTheSameShapeAreRestorable() throws {
        let entries = six.map { zeroed($0.dose, start: $0.start, units: $0.units) }
        let records = six.enumerated().map { index, item in
            pumpBolus(patch: index < 3 ? 7 : 8, sequence: 10 + index, start: item.start.addingTimeInterval(Double(index) - 2.5),
                      delivered: item.units)
        }
        // Les lignes du journal de l'insuline de ces bolus et un autre bolus loin de là.
        let lines = six.map { InsulinLogEntry(id: $0.dose, date: $0.start, kind: .bolus, units: $0.units, declared: false) }
            + [InsulinLogEntry(id: "loin", date: noon.addingTimeInterval(3_600), kind: .bolus, units: 1.5, declared: false)]
        for (index, entry) in entries.enumerated() {
            XCTAssertTrue(entry.discrepancy.hasNoBolusRecord)
            XCTAssertTrue(PumpRestorationPolicy.isCandidate(entry))
            let found = try XCTUnwrap(plan(entry, records: records, lines: lines, journal: entries), entry.id)
            XCTAssertEqual(found.entryID, entry.id)
            XCTAssertEqual(found.loopDoseID, six[index].dose)
            XCTAssertEqual(found.units, six[index].units)
            XCTAssertEqual(found.start, six[index].start)
            XCTAssertEqual(found.patchId, index < 3 ? 7 : 8)
            XCTAssertEqual(found.sequence, 10 + index)
            XCTAssertEqual(found.pumpUnits, six[index].units, accuracy: 1e-9)
            XCTAssertTrue(PumpRestorationPolicy.planMatches(found, entry))
        }
        let verdicts = PumpRestorationPolicy.verdicts(journal: entries, records: records, lines: lines)
        XCTAssertEqual(verdicts.count, 6)
        let plans = PumpRestorationPolicy.plans(verdicts)
        XCTAssertEqual(plans.map(\.loopDoseID), six.map(\.dose), "du plus ancien au plus récent")
        XCTAssertEqual(PumpRestorationPolicy.allTitle(plans), "Rétablir les 6 bolus (14 U)")
    }

    // MARK: - Refus

    func testRefusedWithoutPumpBolus() {
        let entry = zeroed("a1", start: noon, units: 2.5)
        XCTAssertEqual(refusal(entry, records: []), .noPumpBolus)
        // Un enregistrement sans bolus (basale, total du jour) ne prouve rien.
        let basal = PumpRecord(patchId: 7, sequence: 3, type: 2, readAt: noon, clockOffset: 0,
                               basal: PumpBasalSegment(start: noon, end: noon.addingTimeInterval(600), type: 1, endReason: 0,
                                                       rate: 1, delivered: 0.15, percent: 100))
        XCTAssertEqual(refusal(entry, records: [basal]), .noPumpBolus)
        XCTAssertNil(plan(entry, records: [basal]))
    }

    func testRefusedWhenPumpQuantityDiffers() {
        let entry = zeroed("a1", start: noon, units: 2.5)
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 2, programmed: 2.5)]),
                       .differentUnits)
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 3)]), .differentUnits)
        // Le seuil de la vérification (0,1 U) : à 0,1 U d'écart c'est un écart, en dessous c'est concordant.
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 2.4)]), .differentUnits)
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 2.6)]), .differentUnits)
        XCTAssertNotNil(plan(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 2.45)]))
        XCTAssertEqual(plan(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 2.45)])?.units, 2.5,
                       "la quantité rétablie est celle que Loop comptait")
    }

    func testRefusedWhenPumpDeliveredNothing() {
        let entry = zeroed("a1", start: noon, units: 2.5)
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 0, programmed: 2.5)]),
                       .nothingDelivered)
        var broken = pumpBolus(sequence: 3, start: noon, delivered: 2.5)
        broken.bolus?.delivered = .nan
        XCTAssertEqual(refusal(entry, records: [broken]), .nothingDelivered)
    }

    func testRefusedWithTwoPumpBolusesInWindow() {
        let entry = zeroed("a1", start: noon, units: 2.5)
        let first = pumpBolus(sequence: 3, start: noon.addingTimeInterval(-2), delivered: 2.5)
        XCTAssertEqual(refusal(entry, records: [first, pumpBolus(sequence: 4, start: noon.addingTimeInterval(90), delivered: 2.5)]),
                       .severalPumpBoluses)
        // Un second bolus (autre patch, 0 U ou autre quantité) : le doute suffit.
        XCTAssertEqual(refusal(entry, records: [first, pumpBolus(patch: 9, sequence: 1, start: noon.addingTimeInterval(30),
                                                                 delivered: 1)]), .severalPumpBoluses)
        XCTAssertEqual(refusal(entry, records: [first, pumpBolus(sequence: 4, start: noon.addingTimeInterval(60), delivered: 0,
                                                                 programmed: 1)]), .severalPumpBoluses)
        // La même ligne lue deux fois n'est pas dédoublonnée : refus.
        XCTAssertEqual(refusal(entry, records: [first, first]), .severalPumpBoluses)
        // Un second bolus hors de la fenêtre ne gêne pas.
        XCTAssertNotNil(plan(entry, records: [first, pumpBolus(sequence: 4, start: noon.addingTimeInterval(125), delivered: 2.5)]))
    }

    func testRefusedForEntryWithRealReading() {
        let record = pumpBolus(sequence: 3, start: noon, delivered: 2.5)
        // Une vraie lecture de la pompe (numéro de ligne, quantité programmée) : c'est « Annuler la correction ».
        var real = zeroed("a1", start: noon, units: 2.5)
        real.discrepancy = PumpCheckDiscrepancy(id: "p7-s3", kind: .bolus, direction: .less, start: noon, loopUnits: 2.5,
                                                pumpUnits: 0, programmedUnits: 2.5, loopDoseID: "a1", patchId: 7, sequence: 3)
        XCTAssertFalse(PumpRestorationPolicy.isCandidate(real))
        XCTAssertEqual(refusal(real, records: [record]), .notCandidate)

        var ambiguous = zeroed("a1", start: noon, units: 2.5)
        ambiguous.discrepancy.ambiguousMatch = true
        XCTAssertEqual(refusal(ambiguous, records: [record]), .notCandidate)

        var more = zeroed("a1", start: noon, units: 2.5)
        more.discrepancy.direction = .more
        XCTAssertEqual(refusal(more, records: [record]), .notCandidate)

        var basal = zeroed("a1", start: noon, units: 2.5)
        basal.discrepancy.kind = .basal
        XCTAssertEqual(refusal(basal, records: [record]), .notCandidate)

        var renamed = zeroed("a1", start: noon, units: 2.5)
        renamed.discrepancy.id = "loop-autre"
        XCTAssertEqual(refusal(renamed, records: [record]), .notCandidate)
    }

    func testRefusedForOtherStatuses() {
        let record = pumpBolus(sequence: 3, start: noon, delivered: 2.5)
        for status in [PumpCheckEntry.Status.observed, .awaitingConfirmation, .declined] {
            var entry = zeroed("a1", start: noon, units: 2.5)
            entry.status = status
            XCTAssertEqual(refusal(entry, records: [record]), .notCandidate, "\(status)")
        }
        var confirmed = zeroed("a1", start: noon, units: 2.5)
        confirmed.status = .confirmed
        XCTAssertNotNil(plan(confirmed, records: [record]), "confirmée et appliquée : corrigée")
        confirmed.appliedAt = nil
        XCTAssertEqual(refusal(confirmed, records: [record]), .notCandidate, "confirmée, jamais appliquée")
        var resolved = zeroed("a1", start: noon, units: 2.5)
        resolved.resolvedByMatchAt = noon
        XCTAssertEqual(refusal(resolved, records: [record]), .notCandidate)
    }

    func testRefusedForCancelledEntry() {
        let record = pumpBolus(sequence: 3, start: noon, delivered: 2.5)
        var undone = zeroed("a1", start: noon, units: 2.5)
        undone.status = .undone
        undone.undoneAt = noon.addingTimeInterval(86_400)
        XCTAssertFalse(PumpRestorationPolicy.isCandidate(undone))
        XCTAssertEqual(refusal(undone, records: [record]), .cancelled)
        var dated = zeroed("a1", start: noon, units: 2.5)
        dated.undoneAt = noon.addingTimeInterval(86_400)
        XCTAssertEqual(refusal(dated, records: [record]), .cancelled)
    }

    func testRefusedWithPendingStorage() {
        let record = pumpBolus(sequence: 3, start: noon, delivered: 2.5)
        for write in [PumpCheckEntry.LocalWrite.undo, .correction] {
            var entry = zeroed("a1", start: noon, units: 2.5)
            entry.pendingStorage = write
            XCTAssertEqual(refusal(entry, records: [record]), .pendingStorage)
        }
    }

    func testRefusedWhenCorrectionAlreadyTraced() {
        let record = pumpBolus(sequence: 3, start: noon, delivered: 2.5)
        for ids in [["verif-pompe-loop-a1"], [], ["a1", "verif-pompe-loop-a1"], ["autre"]] {
            var entry = zeroed("a1", start: noon, units: 2.5)
            entry.correctionIDs = ids
            XCTAssertFalse(PumpRestorationPolicy.isCandidate(entry))
            XCTAssertEqual(refusal(entry, records: [record]), .correctionTraced, "\(ids)")
        }
    }

    func testRefusedBelowThreshold() {
        let record = pumpBolus(sequence: 3, start: noon, delivered: 0.05)
        XCTAssertEqual(refusal(zeroed("a1", start: noon, units: 0.05), records: [record]), .tooSmall)
        XCTAssertEqual(refusal(zeroed("a1", start: noon, units: .nan), records: [record]), .tooSmall)
        XCTAssertEqual(refusal(zeroed("a1", start: noon, units: .infinity), records: [record]), .tooSmall)
        XCTAssertNotNil(plan(zeroed("a1", start: noon, units: 0.1), records: [pumpBolus(sequence: 3, start: noon, delivered: 0.1)]))
    }

    func testRefusedForClockOffset() throws {
        let entry = zeroed("a1", start: noon, units: 2.5)
        // Décalage inconnu : l'heure de la pompe ne prouve rien.
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 2.5, offset: nil)]), .clockUnknown)
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 2.5, offset: .nan)]), .clockUnknown)
        // Décalage de plus de 2 min : refus, même si l'heure corrigée tombe juste.
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon.addingTimeInterval(121), delivered: 2.5,
                                                          offset: 121)]), .clockUnknown)
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon.addingTimeInterval(-400), delivered: 2.5,
                                                          offset: -400)]), .clockUnknown)
        // Décalage connu et toléré : l'heure de la pompe est ramenée à celle de l'iPhone.
        let ahead = pumpBolus(sequence: 3, start: noon.addingTimeInterval(61), delivered: 2.5, offset: 60)
        let found = try XCTUnwrap(plan(entry, records: [ahead]))
        XCTAssertEqual(found.pumpStart, noon.addingTimeInterval(1))
        // Sans la correction du décalage, ce bolus serait dans la fenêtre : avec elle, il en sort.
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon.addingTimeInterval(100), delivered: 2.5,
                                                          offset: -100)]), .noPumpBolus)
    }

    func testRefusedWhenTooFarInTime() {
        let entry = zeroed("a1", start: noon, units: 2.5)
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon.addingTimeInterval(121), delivered: 2.5)]),
                       .noPumpBolus)
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon.addingTimeInterval(120), delivered: 2.5)]),
                       .noPumpBolus)
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon.addingTimeInterval(-3_600), delivered: 2.5)]),
                       .noPumpBolus)
        XCTAssertNotNil(plan(entry, records: [pumpBolus(sequence: 3, start: noon.addingTimeInterval(119), delivered: 2.5)]))
        XCTAssertNotNil(plan(entry, records: [pumpBolus(sequence: 3, start: noon.addingTimeInterval(-119), delivered: 2.5)]))
    }

    func testRefusedWhenAnotherLoopBolusClaimsThePumpBolus() {
        let entry = zeroed("a1", start: noon, units: 2.5)
        let record = pumpBolus(sequence: 3, start: noon.addingTimeInterval(2), delivered: 2.5)
        let own = InsulinLogEntry(id: "a1", date: noon, kind: .bolus, units: 2.5, declared: false)
        func other(_ gap: TimeInterval, _ units: Double) -> InsulinLogEntry {
            InsulinLogEntry(id: "voisin", date: noon.addingTimeInterval(gap), kind: .bolus, units: units, declared: false)
        }
        XCTAssertEqual(refusal(entry, records: [record], lines: [own, other(60, 2.5)]), .otherLoopBolus)
        XCTAssertEqual(refusal(entry, records: [record], lines: [other(-100, 2.55)]), .otherLoopBolus)
        // Une autre quantité ou un bolus plus loin ne peut pas être ce bolus de pompe.
        XCTAssertNotNil(plan(entry, records: [record], lines: [own, other(60, 0.5)]))
        XCTAssertNotNil(plan(entry, records: [record], lines: [own, other(400, 2.5)]))
        // Une basale au même moment n'est pas un bolus.
        let basal = InsulinLogEntry(id: "basale", date: noon, end: noon.addingTimeInterval(1_800), kind: .tempBasal, rate: 2.5,
                                    declared: false)
        XCTAssertNotNil(plan(entry, records: [record], lines: [own, basal]))
    }

    func testRefusedWhenAnotherJournalEntryConcernsTheSameBolus() {
        let entry = zeroed("a1", start: noon, units: 2.5)
        let record = pumpBolus(sequence: 3, start: noon, delivered: 2.5)
        // La même ligne de pompe a déjà servi à un autre écart (« plus » : la pompe a délivré, Loop comptait 0).
        let more = PumpCheckEntry(
            discrepancy: PumpCheckDiscrepancy(id: "p7-s3", kind: .bolus, direction: .more, start: noon, loopUnits: 0,
                                              pumpUnits: 2.5, programmedUnits: 2.5, patchId: 7, sequence: 3),
            detectedAt: noon, action: .correctNow, status: .corrected, noticeText: "", deliverAt: noon, appliedAt: noon,
            correctionIDs: ["verif-pompe-p7-s3"])
        XCTAssertEqual(refusal(entry, records: [record], journal: [entry, more]), .otherReading)
        // Une autre lecture de la même dose de Loop.
        let reading = PumpCheckEntry(
            discrepancy: PumpCheckDiscrepancy(id: "p7-s9", kind: .bolus, direction: .less, start: noon, loopUnits: 2.5,
                                              pumpUnits: 1, programmedUnits: 2.5, loopDoseID: "a1", patchId: 7, sequence: 9),
            detectedAt: noon, action: .askConfirmation, status: .awaitingConfirmation, noticeText: "", deliverAt: noon)
        XCTAssertEqual(refusal(entry, records: [record], journal: [entry, reading]), .otherReading)
        // Les autres entrées du journal (autre dose, autre ligne) ne gênent pas.
        let elsewhere = zeroed("b2", start: noon.addingTimeInterval(86_400), units: 2.5)
        XCTAssertNotNil(plan(entry, records: [record], journal: [entry, elsewhere]))
    }

    func testConflictIsJudgedAgainFromThePlanAlone() throws {
        // Relu au moment d'écrire : le plan suffit, sans relire l'historique de la pompe.
        let entry = zeroed("a1", start: noon, units: 2.5)
        let found = try XCTUnwrap(plan(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 2.5)]))
        XCTAssertEqual(found.pumpLineID, "p7-s3")
        XCTAssertFalse(PumpRestorationPolicy.hasConflictingEntry(found, journal: []))
        XCTAssertFalse(PumpRestorationPolicy.hasConflictingEntry(found, journal: [entry]))
        let elsewhere = zeroed("b2", start: noon.addingTimeInterval(86_400), units: 2.5)
        XCTAssertFalse(PumpRestorationPolicy.hasConflictingEntry(found, journal: [entry, elsewhere]))
        // Un écart né entre-temps de la même ligne de pompe, quel que soit son statut.
        var more = PumpCheckEntry(
            discrepancy: PumpCheckDiscrepancy(id: "p7-s3", kind: .bolus, direction: .more, start: noon, loopUnits: 0,
                                              pumpUnits: 2.5, programmedUnits: 2.5, loopDoseID: "a1", patchId: 7, sequence: 3),
            detectedAt: noon, action: .correctNow, status: .observed, noticeText: "", deliverAt: noon)
        XCTAssertTrue(PumpRestorationPolicy.hasConflictingEntry(found, journal: [entry, more]))
        more.status = .undone
        more.resolvedByMatchAt = noon
        XCTAssertTrue(PumpRestorationPolicy.hasConflictingEntry(found, journal: [more]))
        // La ligne d'un autre patch ou une basale n'est pas ce bolus.
        var other = more
        other.discrepancy = PumpCheckDiscrepancy(id: "p8-s3", kind: .bolus, direction: .more, start: noon, loopUnits: 0,
                                                 pumpUnits: 2.5, programmedUnits: 2.5, patchId: 8, sequence: 3)
        XCTAssertFalse(PumpRestorationPolicy.hasConflictingEntry(found, journal: [entry, other]))
        other.discrepancy = PumpCheckDiscrepancy(id: "p7-s3", kind: .basal, direction: .more, start: noon, loopUnits: 0,
                                                 pumpUnits: 2.5, patchId: 7, sequence: 3)
        XCTAssertFalse(PumpRestorationPolicy.hasConflictingEntry(found, journal: [entry, other]))
    }

    func testPumpLineIDIsTheOneTheCheckGivesToThatLine() throws {
        // Une ligne de pompe sans dose de Loop en face : la vérification nomme l'écart d'après la ligne elle-même.
        let record = pumpBolus(sequence: 12, start: noon, delivered: 2.5)
        let result = PumpCheck.compare(records: [record], doses: [], coveredUntil: noon.addingTimeInterval(600))
        let found = try XCTUnwrap(plan(zeroed("a1", start: noon, units: 2.5), records: [record]))
        XCTAssertEqual(result.discrepancies.map(\.id), [found.pumpLineID])
        XCTAssertEqual(found.pumpLineID, "p7-s12")
    }

    func testSquarePartCountsAsDelivered() {
        // Bolus duo : la partie immédiate et la partie carrée délivrées font la quantité de Loop.
        let entry = zeroed("a1", start: noon, units: 2.5)
        XCTAssertNotNil(plan(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 1.5, extended: 1)]))
        XCTAssertEqual(refusal(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 2.5, extended: 1)]), .differentUnits)
    }

    // MARK: - Preuve, idempotence

    func testPlanMatchesOnlyItsEntry() throws {
        let entry = zeroed("a1", start: noon, units: 2.5)
        let found = try XCTUnwrap(plan(entry, records: [pumpBolus(sequence: 3, start: noon.addingTimeInterval(2), delivered: 2.5)]))
        XCTAssertTrue(PumpRestorationPolicy.planMatches(found, entry))
        XCTAssertFalse(PumpRestorationPolicy.planMatches(found, zeroed("b2", start: noon, units: 2.5)))
        XCTAssertFalse(PumpRestorationPolicy.planMatches(found, zeroed("a1", start: noon, units: 3)))
        XCTAssertFalse(PumpRestorationPolicy.planMatches(found, zeroed("a1", start: noon.addingTimeInterval(1), units: 2.5)))
        var forged = found
        forged.pumpUnits = 0
        XCTAssertFalse(PumpRestorationPolicy.planMatches(forged, entry))
        forged = found
        forged.pumpStart = noon.addingTimeInterval(600)
        XCTAssertFalse(PumpRestorationPolicy.planMatches(forged, entry))
        forged = found
        forged.units = 5
        XCTAssertFalse(PumpRestorationPolicy.planMatches(forged, entry))
        var undone = entry
        undone.status = .undone
        XCTAssertFalse(PumpRestorationPolicy.planMatches(found, undone))
    }

    func testRestoringTwiceChangesNothingTheSecondTime() {
        let record = pumpBolus(sequence: 3, start: noon, delivered: 2.5)
        var entry = zeroed("a1", start: noon, units: 2.5)
        XCTAssertNotNil(plan(entry, records: [record]))
        // Effet du rétablissement sur le journal : la correction est annulée.
        entry.status = .undone
        entry.undoneAt = noon.addingTimeInterval(86_400)
        XCTAssertEqual(refusal(entry, records: [record]), .cancelled)
        XCTAssertTrue(PumpRestorationPolicy.verdicts(journal: [entry], records: [record], lines: []).isEmpty)
        XCTAssertFalse(PumpRestorationPolicy.concernsAny([entry]))
    }

    func testNoticeNoLongerAsksToCheckAfterRestoration() {
        var entry = zeroed("a1", start: noon, units: 2.5)
        XCTAssertEqual(entry.displayNotice, "Ligne de pompe absente lors du contrôle. Vérifier la correction antérieure.")
        entry.status = .undone
        entry.undoneAt = noon.addingTimeInterval(86_400)
        XCTAssertEqual(entry.displayNotice, "Ligne de pompe absente lors du contrôle. La correction antérieure a été annulée.")
    }

    // MARK: - Phrases

    func testSentences() throws {
        let entry = zeroed("a1", start: noon, units: 2.5)
        let found = try XCTUnwrap(plan(entry, records: [pumpBolus(sequence: 3, start: noon, delivered: 2.5)]))
        XCTAssertEqual(PumpRestorationPolicy.proofText(found, timeZone: paris),
                       "La pompe a délivré 2,5 U le 3 novembre à 12 h 30 : le bolus peut être rétabli.")
        XCTAssertEqual(PumpRestorationPolicy.buttonTitle, "Rétablir le bolus")
        XCTAssertTrue(PumpRestorationPolicy.noInsulinText.hasPrefix("Aucune insuline n'est envoyée"))
        XCTAssertEqual(PumpRestorationPolicy.allTitle([found, found]), "Rétablir les 2 bolus (5 U)")
        XCTAssertEqual(PumpRestorationPolicy.text(.restored(units: 2.5)), "Bolus de 2,5 U rétabli. Aucune insuline n'a été envoyée.")
        XCTAssertEqual(PumpRestorationPolicy.text(.refused(.noPumpBolus)), PumpRestorationPolicy.text(.noPumpBolus))

        for reason in PumpRestorationRefusal.allCases {
            let text = PumpRestorationPolicy.text(reason)
            XCTAssertTrue(text.hasSuffix("."), "\(reason) : phrase complète")
            XCTAssertGreaterThan(text.count, 30, "\(reason)")
            for forbidden in [" - ", " – ", " — ", ", et ", ", ou ", "Glucoprot", "étalé"] {
                XCTAssertFalse(text.contains(forbidden), "\(reason) contient « \(forbidden) »")
            }
        }
        XCTAssertEqual(Set(PumpRestorationRefusal.allCases.map(PumpRestorationPolicy.text)).count,
                       PumpRestorationRefusal.allCases.count, "une phrase par raison")
    }

    func testSummaryOfSeveralRestorations() {
        XCTAssertEqual(PumpRestorationPolicy.summary([.restored(units: 2.5), .restored(units: 1.5)]),
                       "2 bolus rétablis (4 U). Aucune insuline n'a été envoyée.")
        XCTAssertEqual(PumpRestorationPolicy.summary([.restored(units: 2.5)]),
                       "1 bolus rétabli (2,5 U). Aucune insuline n'a été envoyée.")
        XCTAssertEqual(PumpRestorationPolicy.summary([.restored(units: 2.5), .refused(.correctionDoseExists)]),
                       "1 bolus rétabli (2,5 U) et 1 refusé. " + PumpRestorationPolicy.text(.correctionDoseExists)
                       + " Aucune insuline n'a été envoyée.")
        XCTAssertEqual(PumpRestorationPolicy.summary([.refused(.unverified), .refused(.unverified)]),
                       "Aucun bolus rétabli, 2 refusés. " + PumpRestorationPolicy.text(.unverified))
        XCTAssertEqual(PumpRestorationPolicy.summary([]), "Aucun bolus à rétablir : rien n'a changé.")
    }

    // MARK: - Écran

    func testUndoButtonGivesWayToRestoration() {
        let candidate = zeroed("a1", start: noon, units: 2.5)
        XCTAssertTrue(PumpCheckSettingsSection.isCorrected(candidate))
        XCTAssertFalse(PumpCheckSettingsSection.offersUndo(candidate), "« Annuler la correction » y est toujours refusé")
        var real = candidate
        real.discrepancy = PumpCheckDiscrepancy(id: "p7-s3", kind: .bolus, direction: .less, start: noon, loopUnits: 2.5,
                                                pumpUnits: 1, programmedUnits: 2.5, loopDoseID: "a1", patchId: 7, sequence: 3)
        XCTAssertTrue(PumpCheckSettingsSection.offersUndo(real), "les autres corrections gardent leur bouton")
        var undone = real
        undone.status = .undone
        XCTAssertFalse(PumpCheckSettingsSection.offersUndo(undone))
        // Une correction à 0 U sans ligne de pompe que rien ne permet de rétablir : la phrase du refus, pas de bouton mort.
        var traced = candidate
        traced.correctionIDs = ["verif-pompe-loop-a1"]
        XCTAssertFalse(PumpRestorationPolicy.isCandidate(traced))
        XCTAssertTrue(PumpRestorationPolicy.concerns(traced))
        XCTAssertFalse(PumpCheckSettingsSection.offersUndo(traced))
        XCTAssertEqual(PumpRestorationPolicy.verdicts(journal: [traced], records: [], lines: [])[traced.id],
                       .refused(.correctionTraced))
    }

    // MARK: - Réservation dans le journal de la vérification

    private func journal() throws -> PumpCheckJournal {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PumpRestorationTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return PumpCheckJournal(fileURL: directory.appendingPathComponent("pump-check.json"))
    }

    func testReservationMarksTheEntryBeforeTheWrite() throws {
        let journal = try journal()
        journal.add([zeroed("a1", start: noon, units: 2.5)])
        let saved = try XCTUnwrap(journal.entries.first)
        // Le chemin d'annulation existant refuse toujours cette entrée.
        XCTAssertFalse(journal.reserveStorage(saved, operation: .undo))
        XCTAssertFalse(journal.reserveStorage(saved, operation: .correction))
        XCTAssertEqual(journal.entries.first, saved)

        XCTAssertTrue(journal.reserveRestoration(saved))
        let reserved = try XCTUnwrap(PumpCheckJournal(fileURL: journal.fileURL).entries.first)
        XCTAssertEqual(reserved.pendingStorage, .undo)
        XCTAssertEqual(reserved.status, .observed)
        XCTAssertEqual(reserved.action, .observeOnly)
        XCTAssertNil(reserved.notifiedAt)
        XCTAssertNil(reserved.undoneAt)
        XCTAssertEqual(reserved.correctionIDs, ["a1"])
        XCTAssertTrue(reserved.displayNotice.contains("non vérifiée"))
        // Une écriture réservée n'est jamais retentée : ni par l'entrée d'avant, ni par l'entrée réservée.
        XCTAssertFalse(journal.reserveRestoration(saved))
        XCTAssertFalse(journal.reserveRestoration(reserved))
        XCTAssertFalse(PumpRestorationPolicy.isCandidate(reserved))
    }

    func testReservationRefusesEverythingElse() throws {
        let journal = try journal()
        let candidate = zeroed("a1", start: noon, units: 2.5)
        var real = zeroed("b2", start: noon, units: 2.5)
        real.discrepancy = PumpCheckDiscrepancy(id: "p7-s3", kind: .bolus, direction: .less, start: noon, loopUnits: 2.5,
                                                pumpUnits: 1, programmedUnits: 2.5, loopDoseID: "b2", patchId: 7, sequence: 3)
        var undone = zeroed("c3", start: noon, units: 2.5)
        undone.status = .undone
        undone.undoneAt = noon
        journal.add([candidate, real, undone])
        let before = journal.entries
        let saved = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
        let savedCandidate = try XCTUnwrap(saved["loop-a1"]), savedReal = try XCTUnwrap(saved["p7-s3"])
        XCTAssertFalse(journal.reserveRestoration(savedReal), "une vraie lecture passe par l'annulation existante")
        XCTAssertFalse(journal.reserveRestoration(try XCTUnwrap(saved["loop-c3"])))
        // L'entrée a changé depuis sa lecture : refus.
        var stale = savedCandidate
        stale.noticeText = "autre"
        XCTAssertFalse(journal.reserveRestoration(stale))
        // Entrée absente du journal.
        XCTAssertFalse(journal.reserveRestoration(zeroed("zz", start: noon, units: 2.5)))
        XCTAssertEqual(journal.entries, before, "aucun refus n'écrit")
        // L'annulation existante d'une vraie lecture garde son comportement.
        XCTAssertTrue(journal.reserveStorage(savedReal, operation: .undo))
        // L'entrée relue telle quelle est acceptée.
        XCTAssertTrue(journal.reserveRestoration(savedCandidate))
    }

    func testReservationRefusedWhileAnotherWriteIsPendingOnTheSameDose() throws {
        let journal = try journal()
        let candidate = zeroed("a1", start: noon, units: 2.5)
        var pending = zeroed("a1", start: noon, units: 2.5)
        pending.discrepancy = PumpCheckDiscrepancy(id: "p7-s3", kind: .bolus, direction: .less, start: noon, loopUnits: 2.5,
                                                   pumpUnits: 1, programmedUnits: 2.5, loopDoseID: "a1", patchId: 7, sequence: 3)
        pending.pendingStorage = .correction
        journal.add([candidate, pending])
        let saved = try XCTUnwrap(journal.entries.first { $0.id == candidate.id })
        XCTAssertTrue(PumpRestorationPolicy.isCandidate(saved))
        XCTAssertFalse(journal.reserveRestoration(saved))
        XCTAssertNil(journal.entries.first { $0.id == candidate.id }?.pendingStorage)
    }
}
