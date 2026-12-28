import XCTest
@testable import LoopV4Kit

final class IsolationR8Tests:XCTestCase {
    let now=Date(timeIntervalSinceReferenceDate:820000000)
    func fact(_ id:String,_ t:Double,_ u:Double) -> LoopDoseFact {
        let start=now.addingTimeInterval(t)
        return LoopDoseFact(id:id,kind:.bolus,start:start,end:start.addingTimeInterval(60),units:u,
                            rate:nil,automatic:false,manual:false,isPumpCorrection:false)
    }
    func record(_ time:Double) -> PumpRecord {
        PumpRecord(patchId:12,sequence:8,type:1,readAt:now.addingTimeInterval(1000),clockOffset:0,
              bolus:PumpBolus(start:now.addingTimeInterval(time),bolusType:1,wizard:false,cause:0,
              programmed:2,delivered:2,extendedProgrammed:0,extendedMinutes:0,extendedDelivered:0))
    }
    func testPilotMealHistoryRequiresProvenanceAfterReload() throws {
        let legacy = GhostDecision(date: now, correctionUnits: 0, mealUnits: 0, locks: [],
                                   detectedMeal: nil, reason: "ancienne", realBolusUnits: 0,
                                   glucose: 120, insulinOnBoard: 0)
        var simulated = legacy
        simulated.customPilotCalculation = false
        simulated.reason = "simulation"
        var pilot = legacy
        pilot.customPilotCalculation = true
        pilot.reason = "pilote"
        var reconstructed = pilot
        reconstructed.reconstructed = true
        let data = try JSONEncoder().encode([legacy, pilot, simulated, reconstructed])
        let decoded = try JSONDecoder().decode([GhostDecision].self, from: data)
        XCTAssertEqual(GhostEngine.mealHistory(decoded, forPilot: true), [pilot])
        XCTAssertEqual(GhostEngine.mealHistory(decoded, forPilot: false), [legacy, simulated])
    }

    func testAmbiguityCannotAddInsulinToJournal() {
        let r=PumpCheck.compare(records:[record(35)],doses:[fact("a",0,1),fact("b",90,2)],coveredUntil:now.addingTimeInterval(800))
        let actions=r.discrepancies.map { PumpCheckPolicy.decide($0,phase:.active,clockSkewed:false,now:now,timeZone:.current).0 }
        XCTAssertFalse(actions.contains(.correctNow))
        XCTAssertFalse(actions.contains(.askConfirmation))
        XCTAssertFalse(r.discrepancies.isEmpty)
    }
    func testLeftEdgeCannotAddInsulinToJournal() {
        let r=PumpCheck.compare(records:[record(35)],doses:[],coveredUntil:now.addingTimeInterval(800),recordsSince:now)
        XCTAssertFalse(r.discrepancies.contains { PumpCheckPolicy.decide($0,phase:.active,clockSkewed:false,now:now,timeZone:.current).0 == .correctNow })
    }
    func testUnknownNotDisplayedAsDelivered() throws {
        let p=PumpDoseCheck(confirmed:false,programmed:nil,delivered:nil,loopUnits:1,discrepancyID:"loop-abc")
        let e=InsulinLogEntry(id:"abc",date:now,kind:.bolus,units:1,declared:false,pump:p)
        let row=try XCTUnwrap(InsulinLogRow.make(entries:[e],actions:[]).first)
        XCTAssertEqual(row.delivery,.uncertain)
    }
}

extension IsolationR8Tests {
    func testV104ScheduleAndRealEntry() throws {
        let v=AutoMealEpisode(moment:.lunch,mealTime:now,start:now,estimatedUnits:1,baselineGlucose:100)
        let bytes=try JSONEncoder().encode(v)
        XCTAssertFalse(String(decoding:bytes,as:UTF8.self).contains("habitualReminder"))
        var old=try JSONDecoder().decode(AutoMealEpisode.self,from:bytes)
        XCTAssertTrue(old.isScheduleOnly)
        XCTAssertTrue(old.requiresScheduleGuard)
        old.enteredMealID="validated"
        XCTAssertFalse(old.isScheduleOnly)
        XCTAssertFalse(old.requiresScheduleGuard)
        old.habitualReminder=true
        XCTAssertFalse(old.isScheduleOnly)
        XCTAssertTrue(old.requiresScheduleGuard)
        old.enteredMealID=nil
        old.offMeal=true
        XCTAssertFalse(old.isScheduleOnly)
    }
    func testStopBeforeHandoff() {
        let id=UUID(), p=MealStopPermit(episode:id)
        XCTAssertFalse(p.stop(episode:UUID()))
        XCTAssertTrue(p.stop(episode:id))
        XCTAssertFalse(p.claim())
        XCTAssertFalse(p.claim())
    }
    func testStopAfterHandoffIsNotAConfirmation() {
        let id=UUID(), p=MealStopPermit(episode:id)
        XCTAssertTrue(p.claim())
        XCTAssertFalse(p.stop(episode:id))
        XCTAssertFalse(p.claim())
        let second=MealStopPermit(episode:id)
        second.finish()
        XCTAssertFalse(second.claim())
    }
    func testLateEvidenceOverridesPlaceholder() {
        let missing=PumpCheckDiscrepancy(id:"loop-a",kind:.bolus,direction:.less,start:now,
                 loopUnits:2,pumpUnits:0,loopDoseID:"a",patchId:3)
        let zero=PumpCheckDiscrepancy(id:"p3-s4",kind:.bolus,direction:.less,start:now,
                 loopUnits:2,pumpUnits:0,programmedUnits:2,loopDoseID:"a",patchId:3,sequence:4)
        func entry(_ d:PumpCheckDiscrepancy,_ t:Double)->PumpCheckEntry {
            PumpCheckEntry(discrepancy:d,detectedAt:now.addingTimeInterval(t),action:.observeOnly,status:.observed,noticeText:"ancien",deliverAt:now)
        }
        let a=entry(missing,0),b=entry(zero,20)
        XCTAssertEqual(PumpCheckEntry.latestReading(for:"a",in:[a,b]),b)
        XCTAssertEqual(PumpCheckEntry.latestReading(for:"a",in:[b,a]),b)
        XCTAssertNil(PumpCheckEntry.latestReading(for:"z",in:[a,b]))
        for checks in [[a,b],[b,a]] {
            let report = CareReportFiguresBuilder.build(from: now, to: now.addingTimeInterval(90),
                timeZone: TimeZone(secondsFromGMT: 0)!, insulin: [], actions: [], announced: [], cuts: [],
                pilot: [], pumpRecords: [], checks: checks, scheduledBasal: { _,_ in 0 })
            XCTAssertEqual(report.discrepancyLines.count, 1)
            let after = CareReportFiguresBuilder.build(from: now.addingTimeInterval(1), to: now.addingTimeInterval(90),
                timeZone: TimeZone(secondsFromGMT: 0)!, insulin: [], actions: [], announced: [], cuts: [],
                pilot: [], pumpRecords: [], checks: checks, scheduledBasal: { _,_ in 0 })
            XCTAssertTrue(after.discrepancyLines.isEmpty)
            XCTAssertEqual(after.days.map { $0.discrepancies }.reduce(0,+), 0)
            XCTAssertEqual(report.days.map { $0.discrepancies }.reduce(0,+), 1)
        }
    }
    func testCertainDifferenceStillReported() {
        let r=PumpCheck.compare(records:[record(35)],doses:[fact("a",0,1)],coveredUntil:now.addingTimeInterval(800),recordsSince:now.addingTimeInterval(-3600))
        XCTAssertEqual(r.discrepancies.count,1)
        XCTAssertFalse(r.discrepancies[0].blocksCorrection)
    }
}

extension IsolationR8Tests {
    func testReadAfterRelaunchInvalidatesObsoleteDecision() throws {
        for initial in [PumpCheckEntry.Status.observed, .awaitingConfirmation, .confirmed] {
            let path=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let first=PumpCheck.compare(records:[record(35)],doses:[fact("a",0,initial == .observed ? 1:3)],coveredUntil:now.addingTimeInterval(800))
            let prior=try XCTUnwrap(first.discrepancies.first)
            XCTAssertTrue(first.confirmsCurrentBolus(prior))
            let entry=PumpCheckEntry(discrepancy:prior, detectedAt:now,action:initial == .observed ? .correctNow : .askConfirmation,
                                     status:initial,noticeText:"ancien",deliverAt:now,confirmedAt:initial == .confirmed ? now : nil)
            PumpCheckJournal(fileURL:path).add([entry])
            let second=PumpCheck.compare(records:[record(35)],doses:[fact("a",0,initial == .observed ? 1:3),fact("b",90,2)],coveredUntil:now.addingTimeInterval(800))
            XCTAssertFalse(second.confirmsCurrentBolus(prior))
            PumpCheckJournal(fileURL:path).noteRead(second,now:now.addingTimeInterval(1000))
            let restored=PumpCheckJournal(fileURL:path)
            let kept=try XCTUnwrap(restored.entries.first)
            XCTAssertTrue(kept.discrepancy.blocksCorrection)
            XCTAssertEqual(kept.action,.observeOnly)
            XCTAssertEqual(kept.confirmedAt,entry.confirmedAt)
            XCTAssertEqual(kept.status,.observed)
            XCTAssertFalse(PumpReviewList.canAnswer(kept.id,in:restored.entries))
            XCTAssertTrue(restored.dueCorrections(now:now.addingTimeInterval(86400)).isEmpty)
            XCTAssertFalse(kept.displayNotice.contains("ancien"))
        }
    }
    func testCurrentEvidenceRequired() throws {
        var result=PumpCheck.compare(records:[record(35)],doses:[fact("a",0,1)],coveredUntil:now.addingTimeInterval(800))
        let d=try XCTUnwrap(result.discrepancies.first)
        result.clockSkewed=true
        XCTAssertFalse(result.confirmsCurrentBolus(d))
        result.clockSkewed=false
        result.discrepancies[0].pumpUnits=3
        XCTAssertFalse(result.confirmsCurrentBolus(d))
        result.discrepancies=[d,d]
        XCTAssertFalse(result.confirmsCurrentBolus(d))
        result.discrepancies=[]
        XCTAssertFalse(result.confirmsCurrentBolus(d))
    }
    func testZeroAndAmbiguousDoNotDisplayInjected() throws {
        for key in ["p3-s4","ambiguous-abc"] {
            let ambiguous=key.hasPrefix("ambiguous-")
            let p=PumpDoseCheck(confirmed:false,programmed:ambiguous ? nil:1,delivered:ambiguous ? nil:0,loopUnits:1,discrepancyID:key)
            let e=InsulinLogEntry(id:"abc",date:now,kind:.bolus,units:1,declared:false,pump:p)
            let row=try XCTUnwrap(InsulinLogRow.make(entries:[e],actions:[]).first)
            XCTAssertNotEqual(row.delivery,.injected)
            let lines=row.pumpDetailLines()
            if ambiguous {
                XCTAssertEqual(row.delivery,.uncertain)
                XCTAssertTrue(lines.contains { $0.1.contains("rapprochement incertain") })
            } else {
                XCTAssertTrue(lines.contains { $0.0=="Délivré selon la pompe" })
            }
        }
    }
}
