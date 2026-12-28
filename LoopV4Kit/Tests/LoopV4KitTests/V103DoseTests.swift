import XCTest
@testable import LoopV4Kit

/// Règles de dose de la V103 : contrôle final, annulation générale, part sûre, plan à deux parts, prévision avec le repas.
final class V103DoseTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let paris = TimeZone(identifier: "Europe/Paris")!

    // MARK: Contrôle final

    func testFinalCheckRefusesInvalidDoses() {
        for units in [0, -1, Double.nan, .infinity] {
            XCTAssertNotNil(FinalDoseCheck.refusal(units: units, maxBolus: 20, automatic: false))
        }
        XCTAssertNotNil(FinalDoseCheck.refusal(units: 1, maxBolus: nil, automatic: false))
        XCTAssertNotNil(FinalDoseCheck.refusal(units: 1, maxBolus: .nan, automatic: true))
    }

    func testFinalCheckBounds() {
        XCTAssertNil(FinalDoseCheck.refusal(units: 20, maxBolus: 20, automatic: true))
        XCTAssertNotNil(FinalDoseCheck.refusal(units: 20.05, maxBolus: 20, automatic: false))
        XCTAssertNotNil(FinalDoseCheck.refusal(units: 25.05, maxBolus: 30, automatic: true))
        XCTAssertNil(FinalDoseCheck.refusal(units: 25.05, maxBolus: 30, automatic: false), "seconde confirmation à l'écran")
    }

    func testCancellationInvalidatesEarlierSends() {
        let c = BolusCancellation()
        let before = c.generation
        XCTAssertFalse(c.isCancelled(since: before))
        c.cancelAll()
        XCTAssertTrue(c.isCancelled(since: before))
        XCTAssertFalse(c.isCancelled(since: c.generation))
    }

    // MARK: Part sûre

    private func flat(_ mgdl: Double, minutes: Int = 240) -> [GlucosePoint] {
        stride(from: 0, through: minutes, by: 5).map { GlucosePoint(date: t0.addingTimeInterval(Double($0) * 60), mgdl: mgdl) }
    }

    private func safe(_ total: Double, _ points: [GlucosePoint], date: Date? = nil, sensitivity: Double = 40) -> Double? {
        SafeMealPart.units(total: total, predicted: points, forecastDate: date ?? t0, sensitivity: sensitivity, now: t0)
    }

    func testSafePartNeverExceedsHalfAndKeepsForecastAboveFloor() throws {
        XCTAssertEqual(try XCTUnwrap(safe(4, flat(300))), 2, accuracy: 1e-9)
        let points = flat(100)
        let part = try XCTUnwrap(safe(10, points))
        XCTAssertGreaterThan(part, 0)
        XCTAssertLessThan(part, 5)
        for p in points {
            let after = p.mgdl - part * 40 * SafeMealPart.effect(afterMinutes: p.date.timeIntervalSince(t0) / 60)
            XCTAssertGreaterThanOrEqual(after, SafeMealPart.floor - 1e-6)
        }
        XCTAssertEqual((part / 0.05).rounded(), part / 0.05, accuracy: 1e-6, "multiple du pas de la pompe")
    }

    func testSafePartRefusesDoubtfulInputs() {
        XCTAssertNil(safe(4, flat(70)))
        XCTAssertNil(safe(4, []))
        XCTAssertNil(safe(4, flat(.nan)))
        XCTAssertNil(safe(4, flat(200), sensitivity: 0))
        XCTAssertNil(safe(.nan, flat(200)))
        XCTAssertNil(safe(4, flat(200), date: t0.addingTimeInterval(-SafeMealPart.forecastMaxAge - 1)))
    }

    func testSafePartOnlyForLowForecast() {
        XCTAssertTrue(SafeMealPart.isOffered(for: [.lowForecast]))
        XCTAssertFalse(SafeMealPart.isOffered(for: []))
    }

    func testConfirmedPartIsNeverMoreThanShownOrRecalculated() {
        let choice = MealDoseChoice(requestID: nil, total: 6, safe: 2, date: t0)
        XCTAssertEqual(choice.confirmedPart(recalculated: 3, bolusSince: 0, now: t0.addingTimeInterval(60)), 2)
        XCTAssertEqual(choice.confirmedPart(recalculated: 1, bolusSince: 0, now: t0.addingTimeInterval(60)), 1)
        XCTAssertNil(choice.confirmedPart(recalculated: nil, bolusSince: 0, now: t0))
        XCTAssertNil(choice.confirmedPart(recalculated: 2, bolusSince: 0.5, now: t0), "un bolus est parti depuis")
        XCTAssertNil(choice.confirmedPart(recalculated: 2, bolusSince: nil, now: t0), "bolus illisibles")
        XCTAssertNil(choice.confirmedPart(recalculated: 2, bolusSince: 0, now: t0.addingTimeInterval(UserDoseGate.confirmationHold)))
    }

    // MARK: Plan à deux parts et annulation

    private final class Box { var sent: [(Double, UUID)] = []; var done: ((SplitSendResult) -> Void)? }

    private func runner() -> SplitBolusRunner {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v103-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let r = SplitBolusRunner(directory: dir)
        r.limits = { (0.05, 25) }
        return r
    }

    private func env(_ box: Box, forecast: Double = 120, now: Date, answer: SplitSendResult? = .delivered) -> SplitBolusEnvironment {
        SplitBolusEnvironment(minForecastMgdl: { forecast }, glucoseDate: { now }, pumpReachable: { true },
                              send: { u, id, done in box.sent.append((u, id)); if let answer { done(answer) } else { box.done = done } },
                              log: { _, _ in })
    }

    func testSafePartPlanSendsRestAfterDelay() {
        let r = runner(), b = Box()
        XCTAssertNotNil(r.startSafePart(2, rest: 4, now: t0))
        r.tick(now: t0, environment: env(b, now: t0))
        XCTAssertEqual(b.sent.map(\.0), [2])
        let early = t0.addingTimeInterval(15 * 60)
        r.tick(now: early, environment: env(b, now: early))
        XCTAssertEqual(b.sent.count, 1)
        let late = t0.addingTimeInterval(Double(SafeMealPart.restDelayMinutes) * 60)
        r.tick(now: late, environment: env(b, now: late))
        XCTAssertEqual(b.sent.map(\.0), [2, 4])
        XCTAssertFalse(r.isActive)
    }

    /// V104 : le reste n'est plus annulé sans question, il attend la validation (`SplitValidationTests`).
    func testSafePartPlanHoldsRestOnLowForecast() {
        let r = runner(), b = Box()
        r.startSafePart(2, rest: 4, now: t0)
        r.tick(now: t0, environment: env(b, now: t0))
        let late = t0.addingTimeInterval(Double(SafeMealPart.restDelayMinutes) * 60)
        r.tick(now: late, environment: env(b, forecast: 60, now: late))
        XCTAssertEqual(b.sent.map(\.0), [2])
        XCTAssertNotNil(r.pendingValidation(now: late))
    }

    // B1 : la part sûre ne part pas, la dose entière ne doit jamais partir d'un coup.

    /// 25 min plus tard, rien ne part. L'envoi de la dose entière (3 + 5) serait le défaut.
    private func assertNothingEverLeaves(_ r: SplitBolusRunner, _ b: Box, sentBefore: [Double] = [], line: UInt = #line) {
        XCTAssertEqual(r.record?.safePartProgress, .nothingSent, line: line)
        XCTAssertFalse(r.isActive, line: line)
        XCTAssertEqual(r.committedUnits, 0, line: line)
        XCTAssertTrue(r.record?.note?.isEmpty == false, line: line)
        let late = t0.addingTimeInterval(Double(SafeMealPart.restDelayMinutes) * 60)
        r.tick(now: late, environment: env(b, now: late))
        XCTAssertEqual(b.sent.map(\.0), sentBefore, line: line)
    }

    func testFirstSafePartBlockedByPumpCancelsWholePlan() {
        let r = runner(), b = Box()
        r.startSafePart(3, rest: 5, now: t0)
        XCTAssertEqual(r.record?.safePartProgress, .waiting)
        var e = env(b, now: t0); e.pumpReachable = { false }
        r.tick(now: t0, environment: e)
        assertNothingEverLeaves(r, b)
    }

    func testFirstSafePartBlockedByWaitingMealCancelsWholePlan() {
        let r = runner(), b = Box()
        r.startSafePart(3, rest: 5, now: t0)
        var e = env(b, now: t0); e.blockedReason = { "une dose de repas est en attente" }
        r.tick(now: t0, environment: e)
        assertNothingEverLeaves(r, b)
    }

    func testFirstSafePartAnsweredNotSentCancelsWholePlan() {
        let r = runner(), b = Box()
        r.startSafePart(3, rest: 5, now: t0)
        r.tick(now: t0, environment: env(b, now: t0, answer: .notSent))
        assertNothingEverLeaves(r, b, sentBefore: [3])
    }

    func testFirstSafePartRefusedAtLastMomentCancelsWholePlan() {
        let r = runner(), b = Box()
        r.startSafePart(3, rest: 5, now: t0)
        r.tick(now: t0, environment: env(b, now: t0, answer: nil))
        XCTAssertEqual(r.record?.safePartProgress, .waiting)
        r.observe(forecastMinMgdl: 120, glucoseDate: t0, forecastDate: t0.addingTimeInterval(-600))
        XCTAssertNotNil(r.lastMomentRefusal(sendID: b.sent[0].1, now: t0))
        b.done?(.notSent)
        assertNothingEverLeaves(r, b, sentBefore: [3])
    }

    /// V104 : prévision tombée sous 70 au dernier moment, la part sûre attend la validation. Refusée : les deux parts sont annulées.
    func testFirstSafePartLowAtLastMomentAsksThenRefusalCancelsBoth() throws {
        let r = runner(), b = Box()
        r.startSafePart(3, rest: 5, now: t0)
        r.tick(now: t0, environment: env(b, now: t0, answer: nil))
        r.observe(forecastMinMgdl: 60, glucoseDate: t0, forecastDate: t0)
        XCTAssertNotNil(r.lastMomentRefusal(sendID: b.sent[0].1, now: t0))
        b.done?(.notSent)
        XCTAssertEqual(r.record?.safePartProgress, .waiting)
        let asked = try XCTUnwrap(r.pendingValidation(now: t0))
        XCTAssertEqual(asked.nextUnits, 3, accuracy: 1e-9)
        XCTAssertTrue(r.refuseValidation(asked, why: "annulé à ta demande", now: t0))
        assertNothingEverLeaves(r, b, sentBefore: [3])
    }

    func testSafePartProgressSaysSentOnlyAfterDelivery() {
        let r = runner(), b = Box()
        r.startSafePart(3, rest: 5, now: t0)
        r.tick(now: t0, environment: env(b, now: t0, answer: nil))
        XCTAssertEqual(r.record?.safePartProgress, .waiting)
        b.done?(.delivered)
        XCTAssertEqual(r.record?.safePartProgress, .firstSent)
        let u = runner()
        u.startSafePart(3, rest: 5, now: t0)
        u.tick(now: t0, environment: env(Box(), now: t0, answer: .uncertain))
        XCTAssertEqual(u.record?.safePartProgress, .over, "l'alerte d'envoi incertain suffit")
    }

    func testSecondPartIsStillCaughtUp() {
        let r = runner(), b = Box()
        r.startSafePart(3, rest: 5, now: t0)
        r.tick(now: t0, environment: env(b, now: t0))
        let late = t0.addingTimeInterval(Double(SafeMealPart.restDelayMinutes) * 60), later = late.addingTimeInterval(120)
        var e = env(b, now: late); e.pumpReachable = { false }
        r.tick(now: late, environment: e)
        XCTAssertTrue(r.isActive)
        r.tick(now: later, environment: env(b, now: later))
        XCTAssertEqual(b.sent.map(\.0), [3, 5])
    }

    func testRecordFromV102StillDecodes() throws {
        let r = runner()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(XCTUnwrap(r.record))) as? [String: Any])
        json.removeValue(forKey: "cancelsIfFirstUnsent")
        var plan = try XCTUnwrap(json["plan"] as? [String: Any]); plan.removeValue(forKey: "initialLastDate"); json["plan"] = plan
        let old = try JSONDecoder().decode(SplitBolusRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.cancelsIfFirstUnsent)
        XCTAssertEqual(old.committedUnits, 4, accuracy: 1e-9)
    }

    // B2 : écran Bolus rouvert pendant un plan.
    func testBolusScreenNoticeSaysWhatIsLeft() {
        let r = runner(), b = Box()
        XCTAssertNil(r.bolusScreenNotice)
        r.start(kind: .duo, totalUnits: 6, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, now: t0))
        XCTAssertTrue(r.bolusScreenNotice?.hasPrefix("Bolus duo en cours : 3 U restent à envoyer.") == true, r.bolusScreenNotice ?? "nil")
        r.cancel(now: t0)
        XCTAssertNil(r.bolusScreenNotice)
    }

    func testUnsavedPlanCountsForItsOwnMealEvenOnceFinished() throws {
        let r = runner(), b = Box()
        r.start(kind: .duo, totalUnits: 8, durationMinutes: nil, now: t0)
        let plan = UnsavedMealPlan(recordID: try XCTUnwrap(r.record?.id), units: 8, carbs: 60, date: t0)
        r.tick(now: t0, environment: env(b, now: t0))
        XCTAssertEqual(plan.unitsForMeal(carbs: 60, record: r.record, now: t0), 8)
        let end = t0.addingTimeInterval(1800)
        r.tick(now: end, environment: env(b, now: end))
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(plan.unitsForMeal(carbs: 60, record: r.record, now: end), 8, "plan terminé : toujours la dose du repas")
        XCTAssertNil(plan.unitsForMeal(carbs: 20, record: r.record, now: end), "dessert : autre repas")
        XCTAssertNil(plan.unitsForMeal(carbs: 60, record: r.record, now: t0.addingTimeInterval(3 * 3600)))
        XCTAssertEqual(plan.unitsForMeal(carbs: 60, record: nil, now: end), 8)
        let never = runner()
        never.start(kind: .duo, totalUnits: 8, durationMinutes: nil, now: t0); never.cancel(now: t0)
        let cancelled = UnsavedMealPlan(recordID: try XCTUnwrap(never.record?.id), units: 8, carbs: 60, date: t0)
        XCTAssertNil(cancelled.unitsForMeal(carbs: 60, record: never.record, now: t0), "rien n'est parti")
    }

    func testCancelledSendThatNeverLeftIsNotCaughtUp() {
        let r = runner(), b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.tick(now: t0, environment: env(b, now: t0, answer: nil))
        r.cancel(now: t0)
        b.done?(.notSent)
        let t1 = t0.addingTimeInterval(30 * 60)
        r.tick(now: t1, environment: env(b, now: t1))
        XCTAssertEqual(b.sent.count, 1, "aucun nouvel envoi après l'annulation")
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(r.committedUnits, 0, accuracy: 1e-9)
    }

    // MARK: Prévision avec le repas

    func testMealForecastHoldSurvivesDiskAndExpires() throws {
        var hold = MealDoseHold(id: "a", carbs: 40, mealDate: t0, holdStart: t0, estimatedBolusEnd: t0, unitsIndicated: true,
                                waitsForMealForecast: true)
        hold.carbsWrittenAt = t0.addingTimeInterval(2)
        XCTAssertEqual(try JSONDecoder().decode(MealDoseHold.self, from: JSONEncoder().encode(hold)), hold)
        XCTAssertEqual(MealDoseHoldPolicy.expiration(of: hold), t0.addingTimeInterval(MealDoseHoldPolicy.mealForecastLifetime))
        XCTAssertEqual(MealDoseHoldPolicy.expiredReason(of: hold, forecastDate: t0), MealForecastFreshness.expiredText)
        XCTAssertEqual(MealDoseHoldPolicy.expiredReason(of: hold, forecastDate: t0.addingTimeInterval(60)),
                       MealDoseHoldPolicy.mealForecastBlockedText)
    }

    func testOnlyLowForecastWaitsForMeal() {
        XCTAssertTrue(MealDoseHoldPolicy.shouldWaitForMealForecast(.needsFaceID([.lowForecast])))
        XCTAssertFalse(MealDoseHoldPolicy.shouldWaitForMealForecast(.allowed))
        XCTAssertFalse(MealDoseHoldPolicy.shouldWaitForMealForecast(.refused("x")))
    }

    func testCeilingMessageOnlyForIsolated25() {
        XCTAssertFalse(MealAutomaticPolicy.refusalText("dose de 3,25 U refusée") == MealAutomaticPolicy.ceilingMessage)
        XCTAssertFalse(MealAutomaticPolicy.refusalText("dose de 125 U refusée") == MealAutomaticPolicy.ceilingMessage)
        XCTAssertEqual(MealAutomaticPolicy.refusalText("plafond de 25 U"), MealAutomaticPolicy.ceilingMessage)
    }

    // MARK: Repas détecté, observation

    private func input(meals: [MealRecord] = [], ratio: Double = 5, maxBolus: Double = 10) -> GhostInput {
        GhostInput(date: t0, timeZone: paris, glucose: flat(150, minutes: 0), predicted: flat(150), insulinOnBoard: 1,
                   loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100, bolusInProgress: false,
                   activityActive: false, lastAlcohol: nil, meals: meals,
                   therapy: TherapyValues(sensitivity: 20, carbRatio: ratio, target: 100, suspendThreshold: 70, maxBolus: maxBolus),
                   realBolusUnits: 0, predictedInsulinOnly: flat(150))
    }

    private func decision(meal: DetectedMeal?) -> GhostDecision {
        GhostDecision(date: t0, correctionUnits: 0, mealUnits: 2, locks: [], detectedMeal: meal, reason: "test",
                      realBolusUnits: 0, glucose: 150, insulinOnBoard: 1)
    }

    func testDetectedMealPlanIsObservedOnlyWithoutEntry() throws {
        let meal = DetectedMeal(start: t0, estimatedCarbs: 40, insufficientHistory: false, knownMeals: 40)
        let plan = try XCTUnwrap(DetectedMealPlanner.plan(for: decision(meal: meal), input: input()))
        XCTAssertEqual(plan.targetUnits, 8, accuracy: 1e-9)
        XCTAssertEqual(plan.nextPartUnits, 2, accuracy: 1e-9)
        XCTAssertNil(DetectedMealPlanner.plan(for: decision(meal: nil), input: input()))
        let entered = MealRecord(date: t0.addingTimeInterval(-600), carbs: 40, moment: .lunch)
        XCTAssertNil(DetectedMealPlanner.plan(for: decision(meal: meal), input: input(meals: [entered])))
        XCTAssertNil(DetectedMealPlanner.plan(for: decision(meal: meal), input: input(ratio: 0)))
        XCTAssertEqual(try XCTUnwrap(DetectedMealPlanner.plan(for: decision(meal: meal), input: input(maxBolus: 3))).targetUnits, 3)
    }

    // MARK: Journal illisible

    func testUnreadableAnnouncedJournalIsNeverOverwritten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("annonces-\(UUID().uuidString).json")
        try Data("illisible".utf8).write(to: url)
        let journal = AnnouncedMealJournal(fileURL: url)
        XCTAssertFalse(journal.append(AnnouncedMealEntry(date: t0, type: .usual, carbs: 40, totalUnits: 8, proposedFirst: 3), now: t0))
        XCTAssertEqual(try Data(contentsOf: url), Data("illisible".utf8))
    }
}
