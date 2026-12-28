import XCTest
@testable import LoopV4Kit

final class PumpEvidenceTests: XCTestCase {
    let epoch = Date(timeIntervalSinceReferenceDate: 820000000)
    var since: Date { epoch.addingTimeInterval(-48 * 3600) }
    func fact(_ offset: Double) -> LoopDoseFact {
        let start = since.addingTimeInterval(offset)
        return LoopDoseFact(id:"abc",kind:.bolus,start:start,end:start.addingTimeInterval(60),
                            units:2,rate:nil,automatic:false,manual:false,isPumpCorrection:false)
    }
    func check(_ offset: Double) -> PumpCheckResult {
        PumpCheck.compare(records:[], doses:[fact(offset)],coveredUntil:epoch,recordsSince:since)
    }
    func testBorderAndInterior() {
        for offset in [-1,0,1,119.99] { XCTAssertTrue(check(offset).discrepancies.isEmpty) }
        XCTAssertEqual(check(120).discrepancies.count,1)
        XCTAssertEqual(check(121).discrepancies.count,1)
        XCTAssertEqual(PumpCheck.compare(records:[],doses:[fact(1)],coveredUntil:epoch).discrepancies.count,1)
    }
    func testExplicitZeroNotMissing() throws {
        let z = PumpRecord(patchId:12,sequence:9,type:1,readAt:epoch,clockOffset:0,
              bolus:PumpBolus(start:since,bolusType:1,wizard:false,cause:0,programmed:2,delivered:0,
                              extendedProgrammed:0,extendedMinutes:0,extendedDelivered:0))
        let r = PumpCheck.compare(records:[z], doses:[fact(1)],coveredUntil:epoch,recordsSince:since)
        let d = try XCTUnwrap(r.discrepancies.first)
        XCTAssertFalse(d.hasNoBolusRecord)
        XCTAssertEqual(d.sequence,9)
        XCTAssertFalse(PumpCheckPolicy.text(d,observation:true,timeZone:.current).contains("inconnue"))
    }
    func testLegacyZeroIsUnknown() throws {
        let d = try XCTUnwrap(check(121).discrepancies.first)
        XCTAssertTrue(d.hasNoBolusRecord)
        XCTAssertTrue(PumpCheckPolicy.text(d,observation:false,timeZone:.current).contains("inconnue"))
        let check = PumpDoseCheck(confirmed:false,delivered:0,loopUnits:2,discrepancyID:d.id)
        let e = InsulinLogEntry(id:"abc",date:since,kind:.bolus,units:2,declared:false,pump:check)
        let row = try XCTUnwrap(InsulinLogRow.make(entries:[e],actions:[]).first)
        XCTAssertEqual(row.pumpMark,"délivrance inconnue")
        XCTAssertFalse(row.pumpDetailLines().contains { $0.label == "Délivré selon la pompe" })
        XCTAssertEqual(e.units,2)
    }
    func testRestartAndEvidencePriority() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let url=dir.appendingPathComponent("insulin.json")
        let log=InsulinLog(fileURL:url,actions:LoopActionLog(fileURL:nil))
        var dose=InsulinLogEntry(id:"abc",date:since,kind:.bolus,units:2,declared:false,pump:PumpDoseCheck(confirmed:true,delivered:2))
        XCTAssertTrue(log.merge([dose],windowStart:since,now:epoch))
        JournalWriter.shared.flush()
        let next=InsulinLog(fileURL:url,actions:LoopActionLog(fileURL:nil))
        dose.pump=nil
        XCTAssertFalse(next.merge([dose],windowStart:since,now:epoch))
        XCTAssertEqual(next.recent(days:3,now:epoch).first?.pump?.confirmed,true)
        dose.pump=PumpDoseCheck(confirmed:false,programmed:2,delivered:0,discrepancyID:"p12-s9")
        XCTAssertTrue(next.merge([dose],windowStart:since,now:epoch))
        XCTAssertEqual(next.recent(days:3,now:epoch).first?.pump?.delivered,0)
    }
    func testChangedQuantityCannotInheritConfirmation() {
        let log=InsulinLog(fileURL:nil,actions:LoopActionLog(fileURL:nil))
        var dose=InsulinLogEntry(id:"abc",date:since,kind:.bolus,units:2,declared:false,pump:PumpDoseCheck(confirmed:true,delivered:2))
        log.merge([dose],windowStart:since,now:epoch)
        dose.pump=nil
        dose.units=3
        log.merge([dose],windowStart:since,now:epoch)
        XCTAssertNil(log.recent(days:3,now:epoch).first?.pump)
        XCTAssertEqual(log.recent(days:3,now:epoch).first?.units,3)
    }
    func testOnlyUnambiguousLaterProofResolves() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let j=PumpCheckJournal(fileURL:url)
        let d=try XCTUnwrap(check(122).discrepancies.first)
        let e=PumpCheckEntry(discrepancy:d,detectedAt:epoch,action:.askConfirmation,status:.awaitingConfirmation,
                              noticeText:"ancien",deliverAt:epoch)
        j.add([e])
        var r=PumpCheckResult(discrepancies:[],concordant:["abc"],matchedPatches:[12],clockOffset:0,clockSkewed:true)
        j.noteRead(r,now:epoch)
        XCTAssertEqual(j.entries,[e])
        r.clockSkewed=false
        r.concordant=["abc","abc"]
        j.noteRead(r,now:epoch)
        XCTAssertEqual(j.entries,[e])
        r.concordant=["abc"]
        r.discrepancies=[d]
        j.noteRead(r,now:epoch)
        XCTAssertEqual(j.entries,[e])
        r.discrepancies=[]
        j.noteRead(r,now:epoch.addingTimeInterval(-1))
        XCTAssertEqual(j.entries,[e])
        j.noteRead(r,now:epoch.addingTimeInterval(1))
        XCTAssertEqual(j.entries,[e])
        let event=reading()
        let next=epoch.addingTimeInterval(1)
        let valid=PumpCheck.compare(records:[event],doses:[fact(122)],coveredUntil:next)
        j.noteRead(valid,now:next)
        let restored=PumpCheckJournal(fileURL:url)
        let closed=try XCTUnwrap(restored.entries.first)
        XCTAssertEqual(closed.status,.observed)
        XCTAssertEqual(closed.discrepancy,d)
        XCTAssertEqual(closed.noticeText,"ancien")
        XCTAssertNotNil(closed.resolvedByMatchAt)
        XCTAssertFalse(PumpReviewList.canAnswer(d.id,in:restored.entries))
        XCTAssertTrue(restored.dueNotices(now:epoch.addingTimeInterval(3)).isEmpty)
        XCTAssertTrue(restored.dueCorrections(now:epoch.addingTimeInterval(3)).isEmpty)
    }
}

extension PumpEvidenceTests {
    func testArchivedMatchRequiresIndependentEvidenceAndSameAmount() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let j=PumpCheckJournal(fileURL:url)
        let d=try XCTUnwrap(PumpCheck.compare(records:[],doses:[fact(-10)],coveredUntil:epoch).discrepancies.first)
        let e=PumpCheckEntry(discrepancy:d,detectedAt:epoch,action:.askConfirmation,status:.awaitingConfirmation,noticeText:"ancien",deliverAt:epoch)
        j.add([e])
        let dose=InsulinLogEntry(id:"abc",date:d.start,kind:.bolus,units:2,declared:false,pump:PumpDoseCheck(confirmed:true,delivered:2))
        let actual=PumpRecord(patchId:12,sequence:9,type:1,readAt:epoch,clockOffset:0,
              bolus:PumpBolus(start:d.start,bolusType:1,wizard:false,cause:0,programmed:2,delivered:2,
                              extendedProgrammed:0,extendedMinutes:0,extendedDelivered:0))
        var other=dose
        other.id="unknown"
        j.resolveBoundaryEvidence(records:[],lines:[dose],now:epoch)
        j.resolveBoundaryEvidence(records:[actual],lines:[dose,other],now:epoch)
        j.resolveBoundaryEvidence(records:[actual,actual],lines:[dose],now:epoch)
        j.resolveBoundaryEvidence(records:[actual],lines:[],now:epoch)
        XCTAssertEqual(j.entries,[e])
        j.resolveBoundaryEvidence(records:[actual],lines:[dose],now:epoch)
        XCTAssertEqual(j.entries.first?.resolvedByMatchAt,epoch)
        XCTAssertEqual(j.entries.first?.discrepancy,d)
        j.resolveBoundaryEvidence(records:[actual],lines:[dose],now:epoch.addingTimeInterval(60))
        XCTAssertEqual(j.entries.first?.resolvedByMatchAt,epoch)
        XCTAssertTrue(j.dueCorrections(now:epoch).isEmpty)
    }
}

extension PumpEvidenceTests {
    func reading() -> PumpRecord {
        PumpRecord(patchId:12,sequence:9,type:1,readAt:epoch.addingTimeInterval(1),clockOffset:0,
              bolus:PumpBolus(start:fact(122).start,bolusType:1,wizard:false,cause:0,programmed:2,delivered:2,
                              extendedProgrammed:0,extendedMinutes:0,extendedDelivered:0))
    }
    func testCandidatesBeforeDeduplication() {
        let event=reading()
        var other=reading()
        other.sequence=10
        var adjacent=fact(123)
        adjacent.id="other"
        func proof(_ records:[PumpRecord],_ doses:[LoopDoseFact]) -> Bool {
            !PumpCheck.compare(records:records,doses:doses,coveredUntil:epoch.addingTimeInterval(2)).evidence.isEmpty
        }
        XCTAssertTrue(proof([event],[fact(122)]))
        XCTAssertFalse(proof([event,other],[fact(122)]))
        XCTAssertFalse(proof([event],[fact(122),adjacent]))
        XCTAssertFalse(proof([event],[fact(122),fact(402)]))
        other.bolus?.delivered=1.99
        XCTAssertFalse(proof([other],[fact(122)]))
    }
}

extension PumpEvidenceTests {
    func testUnmatchedNeverRequestsOrAppliesCorrection() throws {
        let d=try XCTUnwrap(check(122).discrepancies.first)
        let (action,notice)=PumpCheckPolicy.decide(d,phase:.active,clockSkewed:false,now:epoch,timeZone:.current)
        XCTAssertEqual(action,.observeOnly)
        XCTAssertFalse(notice.asksConfirmation)
        XCTAssertFalse(notice.text.contains("Corriger"))
        var e=PumpCheckEntry(discrepancy:d,detectedAt:epoch,action:.askConfirmation,
                             status:.awaitingConfirmation,noticeText:"ancien",deliverAt:epoch)
        XCTAssertFalse(PumpReviewList.canAnswer(d.id,in:[e]))
        XCTAssertTrue(PumpReviewList([e],focus:nil).pending.isEmpty)
        XCTAssertEqual(PumpReviewList([e],focus:nil).history.count,1)
        XCTAssertFalse(e.displayNotice.contains("Corriger"))
        let j=PumpCheckJournal(fileURL:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        e.confirmedAt=epoch
        e.status = .confirmed
        j.add([e])
        XCTAssertTrue(j.dueCorrections(now:epoch.addingTimeInterval(86400)).isEmpty)
    }
    func testTrueZeroStillUsesOrdinaryReview() throws {
        var record=reading()
        record.bolus?.delivered=0
        let r=PumpCheck.compare(records:[record],doses:[fact(122)],coveredUntil:epoch.addingTimeInterval(5))
        let d=try XCTUnwrap(r.discrepancies.first)
        XCTAssertFalse(d.hasNoBolusRecord)
        XCTAssertEqual(PumpCheckPolicy.decide(d,phase:.active,clockSkewed:false,now:epoch,timeZone:.current).0,.askConfirmation)
    }
}
