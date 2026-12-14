import XCTest
@testable import LoopV4Kit

/// Budget d'une boucle (v98, 3.1) : aucune opération faite à chaque boucle ne lit ni n'écrit plus de 1 Mo, avec un an
/// de données fictives dans chaque journal.
final class JournalBudgetTests: XCTestCase {
    private var dir: URL!
    private let now = Date(timeIntervalSinceReferenceDate: 818_294_400 + 485 * 60)
    private let tz = TimeZone(identifier: "Europe/Paris")!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("budget-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func measure(_ label: String, _ work: () -> Void) -> Int {
        JournalWriter.shared.flush()
        JournalWriter.bytesRead.reset()
        JournalWriter.bytesWritten.reset()
        work()
        JournalWriter.shared.flush()
        let total = JournalWriter.bytesRead.total + JournalWriter.bytesWritten.total
        print("BUDGET \(label) : lu \(JournalWriter.bytesRead.total) o, écrit \(JournalWriter.bytesWritten.total) o")
        return total
    }

    func testLoopPathTouchesLessThanOneMegabyte() throws {
        let year = 365
        let start = now.addingTimeInterval(-Double(year) * 86400)
        let therapy = TherapyValues(sensitivity: 30, carbRatio: 12, target: 110, suspendThreshold: 70, maxBolus: 10)
        let t0 = Date(timeIntervalSinceReferenceDate: 818_294_400)
        let glucose = stride(from: 0.0, through: 485, by: 5).map { m in
            GlucosePoint(date: t0.addingTimeInterval(m * 60), mgdl: 120 + 2.5 * 70 * KalmanCusumTests.absorbed(m - 240, tau: 45))
        }
        func input(_ i: Int) -> MealDetectorInput {
            MealDetectorInput(date: glucose[i].date, timeZone: tz, glucose: Array(glucose[...i]), insulin: [], meals: [],
                              habits: [], therapy: therapy)
        }
        // Un état de détecteurs réel (relu et réécrit à chaque boucle), avant l'année de données.
        let warm = MealDetectorObserver(directory: dir)
        for i in 0..<(glucose.count - 1) { warm.step(input(i)) }
        JournalWriter.shared.flush()

        // Un an de journaux : doses (30 lignes par jour), actions (60), propositions (48), détections, repas, hypos.
        let legacy = dir.appendingPathComponent("insulin-log.json")
        let insulin = DailyJournal<InsulinLogLine>(directory: dir.appendingPathComponent("insulin-log"), prefix: "insulin", retentionDays: nil)
        let actions = DailyJournal<LoopAction>(directory: dir.appendingPathComponent("actions"), prefix: "actions", retentionDays: nil)
        let proposals = DailyJournal<ProposalEvent>(directory: dir.appendingPathComponent("temp-basal-proposals"), prefix: "proposals", retentionDays: nil)
        let detectionsJournal = DailyJournal<MealDetection>(directory: dir.appendingPathComponent("meal-detector"), prefix: "detections", retentionDays: nil)
        let mealsJournal = DailyJournal<EnteredMeal>(directory: dir.appendingPathComponent("meal-detector"), prefix: "meals", retentionDays: nil)
        for d in 0..<year {
            let day = start.addingTimeInterval(Double(d) * 86400)
            try insulin.writeDay(day, lines: (0..<30).map { k in
                let date = day.addingTimeInterval(Double(k) * 2800)
                return InsulinLogLine(op: "add", entry: InsulinLogEntry(id: "d\(d)-\(k)", date: date, end: k % 2 == 0 ? date.addingTimeInterval(1800) : nil,
                                                                     kind: k % 2 == 0 ? .tempBasal : .bolus, units: k % 2 == 0 ? nil : 2.5,
                                                                     rate: k % 2 == 0 ? 0.6 : nil, declared: false, automatic: true))
            })
            try actions.writeDay(day, lines: (0..<60).map { k in
                LoopAction(date: day.addingTimeInterval(Double(k) * 1400), kind: .basalApplied, mode: .closed, simulated: false,
                           rate: 0.5, duration: 1800, reason: "glycémie prévue sous 80 dans 30 min, basale réduite par Loop")
            })
            try proposals.writeDay(day, lines: (0..<48).map { k in
                let date = day.addingTimeInterval(Double(k) * 1800)
                return ProposalEvent(date: date, kind: .proposed, proposal: TempBasalProposal(date: date, rate: 0.4, scheduled: 0.9, glucose: 85, trend: "stable"))
            })
            try detectionsJournal.writeDay(day, lines: (0..<20).map { k in
                MealDetection(detector: "cusum-\(k % 5)", estimatedStart: day, detectedAt: day.addingTimeInterval(Double(k) * 3000), carbs: 40, confidence: 0.7)
            })
            try mealsJournal.writeDay(day, lines: (0..<6).map { EnteredMeal(date: day.addingTimeInterval(Double($0) * 14_000), carbs: 50, moment: .lunch) })
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))

        // Une boucle, journaux relus à froid (premier passage après un lancement).
        let log = InsulinLog(fileURL: legacy, actions: LoopActionLog(fileURL: dir.appendingPathComponent("actions.json")))
        let doses = (0..<14).map { k in
            InsulinLogEntry(id: "d\(year - 1)-\(k)", date: start.addingTimeInterval(Double(year - 1) * 86400 + Double(k) * 2800),
                            kind: .bolus, units: 2.5, declared: false, automatic: true)
        }
        var worst = 0
        worst = max(worst, measure("InsulinLog.merge + recent(14 j)") {
            _ = log.merge(doses, windowStart: now.addingTimeInterval(-7 * 86400), now: now)
            XCTAssertGreaterThan(log.recent(days: 14, now: now).count, 300)
            XCTAssertNotNil(log.lastBolus(before: now))
            _ = log.runningBasal(at: now)
        })
        let actionLog = LoopActionLog(fileURL: dir.appendingPathComponent("actions.json"))
        worst = max(worst, measure("LoopActionLog.append") {
            actionLog.append([LoopAction(date: now, kind: .correction, mode: .closed, simulated: false, units: 0.3, reason: "x")], now: now)
        })
        let proposalLog = ProposalLog(fileURL: dir.appendingPathComponent("temp-basal-proposals.json"))
        worst = max(worst, measure("ProposalLog (ajout, dernière, en cours, répondue)") {
            let p = TempBasalProposal(date: now, rate: 0.4, scheduled: 0.9, glucose: 85, trend: "stable")
            proposalLog.append(.init(date: now, kind: .proposed, proposal: p))
            XCTAssertEqual(proposalLog.latestProposal?.id, p.id)
            XCTAssertNil(proposalLog.runningRaise(now: now))
            XCTAssertFalse(proposalLog.isAnswered(p.id))
        })
        let observer = MealDetectorObserver(directory: dir)
        let stateSize = (try? Data(contentsOf: dir.appendingPathComponent("meal-detections.json")).count) ?? 0
        worst = max(worst, measure("MealDetectorObserver.step à froid") {
            observer.step(input(glucose.count - 1))
            _ = observer.recentDetection(by: "cusum-1", now: now)
        } + stateSize)
        print("BUDGET état des détecteurs : \(stateSize) o")
        XCTAssertLessThan(worst, 1_000_000, "une opération de la boucle touche plus de 1 Mo")

        // Boucle suivante (caches chauds) : écritures et lectures cumulées.
        let second = measure("boucle suivante, tout compris") {
            _ = log.merge(doses, windowStart: now.addingTimeInterval(-7 * 86400), now: now.addingTimeInterval(300))
            _ = log.recent(days: 14, now: now.addingTimeInterval(300))
            actionLog.append([LoopAction(date: now, kind: .correction, mode: .closed, simulated: false, units: 0.3, reason: "x")], now: now)
            proposalLog.append(.init(date: now.addingTimeInterval(300), kind: .expired,
                                     proposal: TempBasalProposal(date: now, rate: 0.4, scheduled: 0.9, glucose: 85, trend: "stable")))
            observer.step(input(glucose.count - 1))
        }
        XCTAssertLessThan(second, 1_000_000)
    }
}
