import XCTest
@testable import LoopV4Kit

final class HypoGuardSettingsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private func points(_ values: [Double]) -> [GlucosePoint] {
        values.enumerated().map { GlucosePoint(date: now.addingTimeInterval(Double($0.offset - values.count + 1) * 300), mgdl: $0.element) }
    }
    private func hour(_ h: Int) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = paris
        return c.date(from: DateComponents(year: 2027, month: 1, day: 5, hour: h))!
    }

    /// Fige les valeurs d'origine : un changement involontaire fait échouer ce test.
    func testStandardValuesAreFrozen() {
        let s = HypoGuardSettings()
        XCTAssertEqual([s.urgentLow, s.fastCeiling, s.fastRate, s.slowCeiling, s.slowDrop], [70, 100, 2, 95, 5])
        XCTAssertEqual([s.longCutMinutes, s.shortCutMinutes], [60, 30])
        XCTAssertTrue(s.urgentEnabled && s.fastEnabled && s.slowEnabled)
        XCTAssertEqual([s.urgentLow, s.fastCeiling, -s.fastRate, s.slowCeiling, s.slowDrop],
                       [HypoGuard.urgentLow, HypoGuard.fastDropCeiling, HypoGuard.fastRate, HypoGuard.slowDropCeiling, HypoGuard.slowDrop])
        XCTAssertEqual(HypoGuardSettings.floor, 55)
        XCTAssertEqual(HypoGuardSettingsStore.lowPredictionStandard, 90)
    }

    func testEachTriggerCanBeTurnedOff() {
        var s = HypoGuardSettings(); s.fastEnabled = false
        XCTAssertNil(HypoGuard.evaluate(glucose: points([130, 118, 106, 98]), now: now, settings: s))
        s = HypoGuardSettings(); s.slowEnabled = false
        XCTAssertNil(HypoGuard.evaluate(glucose: points([104, 101, 98, 95]), now: now, settings: s))
        s = HypoGuardSettings(); s.urgentEnabled = false
        XCTAssertNil(HypoGuard.evaluate(glucose: points([68, 68, 68, 68]), now: now, settings: s))
    }

    /// Décision de conception : courbe plate après une baisse, basale coupée sans son ; vraie baisse, avec son.
    func testFlatCurveCutsWithoutSound() throws {
        let none = HypoGuard.MealContext(lastBolusedMeal: nil, predictedMinimum: nil), s = HypoGuardSettings()
        let flat = try XCTUnwrap(HypoGuard.evaluate(glucose: points([101, 98, 95, 95]), now: now, settings: s))
        XCTAssertEqual(flat.trigger, .slowDrop)
        XCTAssertEqual(flat.cutMinutes, 30, "la coupure reste")
        XCTAssertTrue(HypoGuard.isSilent(flat, settings: s, meal: none, now: now))
        let falling = try XCTUnwrap(HypoGuard.evaluate(glucose: points([101, 98, 95, 94]), now: now, settings: s))
        XCTAssertFalse(HypoGuard.isSilent(falling, settings: s, meal: none, now: now))
        let low = try XCTUnwrap(HypoGuard.evaluate(glucose: points([80, 74, 68, 68]), now: now, settings: s))
        XCTAssertEqual(low.trigger, .urgentLow)
        XCTAssertFalse(HypoGuard.isSilent(low, settings: s, meal: none, now: now), "sous 70, plate ou non : sonne")
    }

    /// Une alarme restée muette ne fait jamais taire la vraie baisse qui suit.
    func testSilentAlarmNeverDelaysASound() {
        let before = now.addingTimeInterval(-5 * 60)
        XCTAssertFalse(HypoGuard.isTooSoon(.slowDrop, silent: false, last: before, lastSounded: nil, now: now))
        XCTAssertTrue(HypoGuard.isTooSoon(.slowDrop, silent: false, last: before, lastSounded: before, now: now))
        XCTAssertTrue(HypoGuard.isTooSoon(.slowDrop, silent: true, last: before, lastSounded: nil, now: now))
        XCTAssertFalse(HypoGuard.isTooSoon(.slowDrop, silent: false, last: before, lastSounded: now.addingTimeInterval(-15 * 60), now: now))
    }

    func testUnder55AlwaysAlertsAndSounds() {
        var s = HypoGuardSettings()
        s.urgentEnabled = false; s.fastEnabled = false; s.slowEnabled = false; s.fastSound = .silent; s.slowSound = .silent
        let d = HypoGuard.evaluate(glucose: points([54, 54, 54, 54]), now: now, settings: s)
        XCTAssertEqual(d?.trigger, .urgentLow)
        let context = HypoGuard.MealContext(lastBolusedMeal: now, predictedMinimum: 120)
        XCTAssertFalse(HypoGuard.isSilent(d!, settings: s, meal: context, now: now))
        let fast = HypoGuard.Decision(trigger: .fastDrop, glucose: 54, ratePerMinute: -3, cutMinutes: 60)
        XCTAssertFalse(HypoGuard.isSilent(fast, settings: s, meal: context, now: now))
    }

    func testThresholdsAndCutsFollowSettings() {
        var s = HypoGuardSettings(); s.slowCeiling = 85; s.shortCutMinutes = 20
        XCTAssertNil(HypoGuard.evaluate(glucose: points([104, 101, 98, 95]), now: now, settings: s))
        XCTAssertEqual(HypoGuard.evaluate(glucose: points([92, 90, 87, 84]), now: now, settings: s)?.cutMinutes, 20)
    }

    func testOutOfBoundsAndUnreadableValuesFallBack() throws {
        var s = HypoGuardSettings(); s.urgentLow = 10; s.fastRate = .nan; s.longCutMinutes = 900
        let c = s.clamped()
        XCTAssertEqual(c.urgentLow, 60); XCTAssertEqual(c.fastRate, 2); XCTAssertEqual(c.longCutMinutes, 120)
        let old = try JSONDecoder().decode(HypoGuardSettings.self, from: Data(#"{"slowDrop":8,"fastEnabled":"?"}"#.utf8))
        XCTAssertEqual(old.slowDrop, 8); XCTAssertTrue(old.fastEnabled); XCTAssertEqual(old.urgentLow, 70)
    }

    func testAfterMealPauseOnlyMutesTheSlowDrop() {
        let slow = HypoGuard.Decision(trigger: .slowDrop, glucose: 90, ratePerMinute: -0.4, cutMinutes: 30)
        let s = HypoGuardSettings(), day = hour(14)
        func silent(_ minutesAgo: Double?, _ low: Double?, _ d: HypoGuard.Decision? = nil) -> Bool {
            HypoGuard.isSilent(d ?? slow, settings: s, meal: .init(lastBolusedMeal: minutesAgo.map { day.addingTimeInterval(-$0 * 60) }, predictedMinimum: low), now: day, timeZone: paris)
        }
        XCTAssertTrue(silent(60, 85))
        XCTAssertFalse(silent(60, 69), "prévision sous 70 : elle sonne")
        XCTAssertFalse(silent(60, nil), "prévision inconnue : elle sonne")
        XCTAssertFalse(silent(121, 85), "plus de 2 h")
        XCTAssertFalse(silent(nil, 85))
        XCTAssertFalse(silent(60, 85, .init(trigger: .urgentLow, glucose: 66, ratePerMinute: nil, cutMinutes: 60)))
        XCTAssertFalse(silent(60, 85, .init(trigger: .fastDrop, glucose: 96, ratePerMinute: -2.5, cutMinutes: 60)))
    }

    func testSoundChoices() {
        var s = HypoGuardSettings(); s.fastSound = .notAtNight
        let none = HypoGuard.MealContext(lastBolusedMeal: nil, predictedMinimum: nil)
        let fast = HypoGuard.Decision(trigger: .fastDrop, glucose: 96, ratePerMinute: -2.5, cutMinutes: 60)
        XCTAssertTrue(HypoGuard.isSilent(fast, settings: s, meal: none, now: hour(3), timeZone: paris))
        XCTAssertFalse(HypoGuard.isSilent(fast, settings: s, meal: none, now: hour(14), timeZone: paris))
        var low = fast; low.glucose = 68
        XCTAssertFalse(HypoGuard.isSilent(low, settings: s, meal: none, now: hour(3), timeZone: paris), "sous 70 : sonne")
    }

    func testStoreRoundTripAndLowPredictionBounds() {
        let name = "hypoguard.\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = HypoGuardSettingsStore(defaults: defaults)
        XCTAssertEqual(store.settings, HypoGuardSettings()); XCTAssertEqual(store.lowPredictionLimit, 90)
        var s = HypoGuardSettings(); s.slowCeiling = 90; store.settings = s
        XCTAssertEqual(HypoGuardSettingsStore(defaults: defaults).settings.slowCeiling, 90)
        store.lowPredictionLimit = 40; XCTAssertEqual(store.lowPredictionLimit, 70)
        store.lowPredictionLimit = 80; XCTAssertEqual(store.lowPredictionLimit, 80)
    }

    func testJournalKeepsWhyItRang() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = HypoGuardJournal(directory: folder)
        let d = HypoGuard.Decision(trigger: .slowDrop, glucose: 90, ratePerMinute: -0.4, cutMinutes: 30)
        journal.append(HypoGuardEvent(date: now, decision: d, cut: .started, sounded: false))
        let events = journal.events(from: now.addingTimeInterval(-60), to: now.addingTimeInterval(60))
        XCTAssertEqual(events.count, 1)
        XCTAssertTrue(events[0].line(timeZone: paris).hasSuffix("baisse progressive, 90 mg/dL, -0,4 mg/dL par minute, basale coupée, sans son"))
    }
}

final class HypoGuardContextTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func input(boluses: [InjectedBolus]?, low: Double = 95) -> GhostInput {
        var i = GhostInput(date: now, timeZone: .current, glucose: [], predicted: [100, low, 120].enumerated().map {
            GlucosePoint(date: now.addingTimeInterval(Double($0.offset) * 300), mgdl: $0.element) },
            insulinOnBoard: 0, loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100, bolusInProgress: false,
            activityActive: false, lastAlcohol: nil,
            meals: [MealRecord(date: now.addingTimeInterval(-3600), carbs: 50, moment: .lunch)],
            therapy: TherapyValues(sensitivity: 50, carbRatio: 10, target: 110, suspendThreshold: 80, maxBolus: 10), realBolusUnits: 0)
        i.injectedBoluses = boluses
        return i
    }

    func testMealNeedsARealBolus() {
        XCTAssertNil(HypoGuard.MealContext(input: input(boluses: nil)).lastBolusedMeal)
        XCTAssertNil(HypoGuard.MealContext(input: input(boluses: [])).lastBolusedMeal)
        let c = HypoGuard.MealContext(input: input(boluses: [InjectedBolus(date: now.addingTimeInterval(-3700), units: 4, automatic: false)]))
        XCTAssertEqual(c.lastBolusedMeal, now.addingTimeInterval(-3600)); XCTAssertEqual(c.predictedMinimum, 95)
    }

    func testOldContextIsUnknown() {
        let store = HypoGuardContext()
        XCTAssertNil(store.current(now: now).predictedMinimum)
        store.update(input(boluses: []))
        XCTAssertEqual(store.current(now: now.addingTimeInterval(300)).predictedMinimum, 95)
        XCTAssertNil(store.current(now: now.addingTimeInterval(12 * 60)).predictedMinimum)
    }
}
