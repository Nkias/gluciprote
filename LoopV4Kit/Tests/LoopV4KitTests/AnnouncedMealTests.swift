import XCTest
@testable import LoopV4Kit

/// « Je mange » : calcul pur du repas annoncé (types, parts, plancher de 90).
final class AnnouncedMealTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        // Mercredi 2 décembre 2026 : jour ouvré.
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: hour, minute: minute))!
    }

    private func habit(_ moment: MealMoment, _ hour: Int, _ minute: Int, carbs: Double,
                       dayKind: DayKind = .workday) -> MealHabit {
        MealHabit(moment: moment, dayKind: dayKind, usualStart: DateComponents(hour: hour, minute: minute),
                  estimatedCarbs: carbs, usualRise: 40, knownMeals: 40, insufficientHistory: false)
    }

    private func plan(_ type: AnnouncedMealType, carbs: Double = 60, ratio: Double = 10, glucose: Double? = 300,
                      glucoseDate: Date? = nil, iob: Double = 0, reco: Double? = 1000) -> AnnouncedMealPlan {
        let now = date(12, 30)
        return AnnouncedMeal.plan(
            type: type, reference: AnnouncedMealReference(moment: .lunch, carbs: carbs),
            settings: .default, carbRatio: ratio, sensitivity: 40, glucose: glucose,
            glucoseDate: glucoseDate ?? now, insulinOnBoard: iob, loopRecommendation: reco, now: now)
    }

    func testUsualMealWholeDoseAtTheGesture() {
        let p = plan(.usual)
        XCTAssertEqual(p.totalUnits, 6, accuracy: 0.001)
        XCTAssertEqual(p.firstUnits, 6, accuracy: 0.001)
    }

    func testRestaurantIsBiggerAndHalf() {
        let p = plan(.restaurant)
        XCTAssertEqual(p.carbs, 78, accuracy: 0.001)
        XCTAssertEqual(p.totalUnits, 7.8, accuracy: 0.001)
        XCTAssertEqual(p.firstUnits, 7.8, accuracy: 0.001)
    }

    func testFastFoodSeventyPercent() {
        let p = plan(.fastFood)
        XCTAssertEqual(p.totalUnits, 6, accuracy: 0.001)
        XCTAssertEqual(p.firstUnits, 6, accuracy: 0.001)
    }

    func testSnackIsFifteenPercentOfUsualMeal() {
        let p = plan(.snack)
        XCTAssertEqual(p.carbs, 15, accuracy: 0.001)
        XCTAssertEqual(p.totalUnits, 1.5, accuracy: 0.001)
        XCTAssertEqual(p.firstUnits, 1.5, accuracy: 0.001)
    }

    func testGouterAndAperoTotals() {
        let gouter = plan(.gouter, carbs: 20)
        XCTAssertEqual(gouter.totalUnits, 1.6, accuracy: 0.001)
        XCTAssertEqual(gouter.firstUnits, 1.6, accuracy: 0.001)
        let apero = plan(.apero, carbs: 20)
        XCTAssertEqual(apero.totalUnits, 1.0, accuracy: 0.001)
        XCTAssertEqual(apero.firstUnits, 1.0, accuracy: 0.001)
    }

    func testFloorNinetyLimitsFirst() {
        // Points 61 et 62 : le plancher ne retient plus de part ; glycémie basse : toute la dose, avec Face ID.
        XCTAssertEqual(plan(.usual, glucose: 110, iob: 0.2).firstUnits, 5.8, accuracy: 1e-9)
        let low = plan(.usual, glucose: 85)
        XCTAssertEqual(low.firstUnits, 6, accuracy: 1e-9)
        XCTAssertEqual(low.faceIDReasons, [.lowGlucose])
    }

    func testLoopRecommendationCaps() {
        let p = plan(.usual, reco: 2.0)
        XCTAssertEqual(p.firstUnits, 2.0, accuracy: 0.001)
        XCTAssertEqual(p.totalUnits, 2.0, accuracy: 0.001)
    }

    func testStaleOrMissingGlucoseGivesZeroFirst() {
        XCTAssertEqual(plan(.usual, glucose: nil).firstUnits, 0)
        XCTAssertEqual(plan(.usual, glucoseDate: date(12, 30).addingTimeInterval(-16 * 60)).firstUnits, 0)
        XCTAssertGreaterThan(plan(.usual, glucoseDate: date(12, 30).addingTimeInterval(-14 * 60)).firstUnits, 0)
    }

    func testNoHabitGivesNilReference() {
        XCTAssertNil(AnnouncedMeal.reference(type: .usual, habits: [], now: date(13), timeZone: paris))
    }

    func testReferencePicksNearestMainMeal() {
        let habits = [habit(.lunch, 12, 30, carbs: 60), habit(.dinner, 19, 30, carbs: 80)]
        let ref = AnnouncedMeal.reference(type: .usual, habits: habits, now: date(13), timeZone: paris)
        XCTAssertEqual(ref?.moment, .lunch)
        XCTAssertEqual(ref?.carbs, 60)
    }

    func testAperoWithoutSnackHabitUsesQuarterOfNearestMeal() {
        let habits = [habit(.dinner, 19, 30, carbs: 80)]
        let ref = AnnouncedMeal.reference(type: .apero, habits: habits, now: date(18), timeZone: paris)
        XCTAssertEqual(ref?.carbs ?? 0, 20, accuracy: 0.001)
    }

    func testSettingsClampedToBounds() {
        var s = AnnouncedMealSettings.default
        s.share[.usual] = 0.95
        s.share[.gouter] = 1.5
        s.size[.restaurant] = 3
        s.size[.snack] = 0
        let c = s.clamped()
        XCTAssertEqual(c.share[.usual], 0.8)
        XCTAssertEqual(c.share[.gouter], 1.0)
        XCTAssertEqual(c.size[.restaurant], 2)
        XCTAssertEqual(c.size[.snack], 0.1)
    }

    func testFreshnessBoundaries() {
        let now = date(12, 30)
        XCTAssertGreaterThan(plan(.usual, glucoseDate: now.addingTimeInterval(-15 * 60)).firstUnits, 0)
        XCTAssertEqual(plan(.usual, glucoseDate: now.addingTimeInterval(-15 * 60 - 1)).firstUnits, 0)
        XCTAssertGreaterThan(plan(.usual, glucoseDate: now.addingTimeInterval(60)).firstUnits, 0)
        XCTAssertEqual(plan(.usual, glucoseDate: now.addingTimeInterval(61)).firstUnits, 0)
    }

    func testFirstDoseNotCappedByAutoMealStep() {
        // 200 g / 10 = 20 U, toute la dose part : pas de plafond à 5 U.
        XCTAssertEqual(plan(.usual, carbs: 200, glucose: 600).firstUnits, 20, accuracy: 0.001)
    }

    func testNonPositiveRatioAndSensitivity() {
        let p = plan(.usual, ratio: 0)
        XCTAssertEqual(p.totalUnits, 0)
        XCTAssertEqual(p.firstUnits, 0)
        let now = date(12, 30)
        let q = AnnouncedMeal.plan(
            type: .usual, reference: AnnouncedMealReference(moment: .lunch, carbs: 60), settings: .default,
            carbRatio: 10, sensitivity: 0, glucose: 300, glucoseDate: now, insulinOnBoard: 0,
            loopRecommendation: nil, now: now)
        XCTAssertEqual(q.firstUnits, 0)
    }

    func testNegativeCarbsGiveZero() {
        let p = plan(.usual, carbs: -50)
        XCTAssertEqual(p.carbs, 0)
        XCTAssertEqual(p.totalUnits, 0)
    }

    func testTotalCappedByBolusCeiling() {
        let p = plan(.usual, carbs: 1000, ratio: 5, glucose: 600)
        XCTAssertEqual(p.totalUnits, BolusCeiling.limit, accuracy: 0.001)
    }

    func testAperoIgnoresFarSnackHabit() {
        let habits = [habit(.morningSnack, 10, 0, carbs: 30), habit(.dinner, 19, 30, carbs: 80)]
        let ref = AnnouncedMeal.reference(type: .apero, habits: habits, now: date(18), timeZone: paris)
        XCTAssertEqual(ref?.carbs ?? 0, 20, accuracy: 0.001)
    }

    func testAperoUsesNearSnackHabit() {
        let habits = [habit(.afternoonSnack, 16, 30, carbs: 30), habit(.dinner, 19, 30, carbs: 80)]
        let ref = AnnouncedMeal.reference(type: .apero, habits: habits, now: date(18), timeZone: paris)
        XCTAssertEqual(ref?.carbs ?? 0, 30, accuracy: 0.001)
    }

    // MARK: - Réglages et journal

    private func tempURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
    }

    func testSettingsStoreDefaultsWhenMissing() {
        let store = AnnouncedMealSettingsStore(fileURL: tempURL("s.json"))
        XCTAssertEqual(store.settings, .default)
        let bad = tempURL("bad.json")
        try? Data("pas du json".utf8).write(to: bad)
        XCTAssertEqual(AnnouncedMealSettingsStore(fileURL: bad).settings, .default)
    }

    func testSettingsStoreRoundTripClamped() throws {
        let url = tempURL("s.json")
        let store = AnnouncedMealSettingsStore(fileURL: url)
        var s = AnnouncedMealSettings.default
        s.share[.usual] = 0.95
        s.size[.restaurant] = 1.5
        try store.set(s)
        let read = AnnouncedMealSettingsStore(fileURL: url).settings
        XCTAssertEqual(read.share[.usual], 0.8)
        XCTAssertEqual(read.size[.restaurant], 1.5)
        XCTAssertEqual(url.lastPathComponent.hasSuffix("s.json"), true)
    }

    func testDefaultSettingsFileName() {
        XCTAssertEqual(AnnouncedMealSettingsStore.defaultURL.lastPathComponent, "announced-meal-settings.json")
        XCTAssertEqual(AnnouncedMealJournal.defaultURL.lastPathComponent, "announced-meals.json")
    }

    private func entry(_ date: Date, _ type: AnnouncedMealType = .usual) -> AnnouncedMealEntry {
        AnnouncedMealEntry(date: date, type: type, carbs: 60, totalUnits: 6, proposedFirst: 3.6,
                           sentFirst: nil, carbEntryID: nil, riseGlucose: nil)
    }

    func testJournalPurgesAfterOneYear() {
        let journal = AnnouncedMealJournal(fileURL: tempURL("j.json"))
        let now = date(12)
        journal.append(entry(now.addingTimeInterval(-366 * 86400)), now: now.addingTimeInterval(-366 * 86400))
        journal.append(entry(now.addingTimeInterval(-364 * 86400)), now: now.addingTimeInterval(-364 * 86400))
        journal.append(entry(now), now: now)
        let all = journal.entries(since: .distantPast)
        XCTAssertEqual(all.count, 2)
        XCTAssertFalse(all.contains { $0.date == now.addingTimeInterval(-366 * 86400) })
    }

    func testJournalLastApero() {
        let journal = AnnouncedMealJournal(fileURL: tempURL("j.json"))
        let now = date(20)
        XCTAssertNil(journal.lastApero(now: now))
        journal.append(entry(now.addingTimeInterval(-7200), .apero), now: now)
        journal.append(entry(now.addingTimeInterval(-3600), .apero), now: now)
        journal.append(entry(now.addingTimeInterval(-600), .usual), now: now)
        journal.append(entry(now.addingTimeInterval(3600), .apero), now: now)
        XCTAssertEqual(journal.lastApero(now: now), now.addingTimeInterval(-3600))
    }

    func testJournalUpdate() {
        let journal = AnnouncedMealJournal(fileURL: tempURL("j.json"))
        let now = date(12)
        journal.append(entry(now), now: now)
        journal.update(id: now) { $0.sentFirst = 2.5 }
        XCTAssertEqual(journal.entries(since: .distantPast).first?.sentFirst, 2.5)
    }

    // MARK: - Apéro ou goûter, basale et alerte après un apéro (tâche 5)

    func testCappedRaiseRefusedDuringAperoWatch() {
        let now = date(20)
        let aperoEnd = now.addingTimeInterval(-3600).addingTimeInterval(AnnouncedMeal.aperoWatch)
        XCTAssertNil(AutomaticBasal.cappedRaise(rate: 1.5, scheduled: 1, insulinOnBoard: 1,
                                                noRaiseUntil: aperoEnd, now: now))
        // Juste avant la fin des 6 h : toujours refusée.
        XCTAssertNil(AutomaticBasal.cappedRaise(rate: 1.5, scheduled: 1, insulinOnBoard: 1,
                                                noRaiseUntil: now.addingTimeInterval(1), now: now))
        // Les 6 h passées : plafonds habituels seulement (×2, 8 U).
        XCTAssertEqual(AutomaticBasal.cappedRaise(rate: 3, scheduled: 1, insulinOnBoard: 1,
                                                  noRaiseUntil: now, now: now) ?? -1, 2, accuracy: 0.001)
        XCTAssertNil(AutomaticBasal.cappedRaise(rate: 1.5, scheduled: 1, insulinOnBoard: 9,
                                                noRaiseUntil: now.addingTimeInterval(-60), now: now))
    }

    func testCappedRaiseUnchangedWithoutApero() {
        XCTAssertEqual(AutomaticBasal.cappedRaise(rate: 1.5, scheduled: 1, insulinOnBoard: 1) ?? -1, 1.5, accuracy: 0.001)
        XCTAssertEqual(AutomaticBasal.cappedRaise(rate: 3, scheduled: 1, insulinOnBoard: 1,
                                                  noRaiseUntil: nil) ?? -1, 2, accuracy: 0.001)
        XCTAssertNil(AutomaticBasal.cappedRaise(rate: 1.5, scheduled: 1, insulinOnBoard: 8.5, noRaiseUntil: nil))
        XCTAssertNil(AutomaticBasal.cappedRaise(rate: 1.5, scheduled: 1, insulinOnBoard: nil, noRaiseUntil: nil))
        XCTAssertNil(AutomaticBasal.cappedRaise(rate: 0.8, scheduled: 1, insulinOnBoard: 1, noRaiseUntil: nil))
    }

    func testShouldAskSnackOnlyUnusualTimeByDay() {
        let now = date(17)
        func ask(_ alert: MealAlert?, at time: Date? = nil, active: Bool = false, asked: Date? = nil,
                 announced: Date? = nil) -> Bool {
            AnnouncedMeal.shouldAskSnack(alert: alert, now: time ?? now, timeZone: paris, autoMealActive: active,
                                         lastAsked: asked, lastAnnounced: announced)
        }
        XCTAssertTrue(ask(.unusualTime))
        XCTAssertFalse(ask(nil))
        XCTAssertFalse(ask(.riseTooStrong))
        XCTAssertFalse(ask(.noRiseAtUsualTime))
        // La nuit : jamais.
        XCTAssertFalse(ask(.unusualTime, at: date(2)))
        XCTAssertTrue(ask(.unusualTime, at: date(6)))
        // Repas automatique en cours : jamais.
        XCTAssertFalse(ask(.unusualTime, active: true))
        // Déjà demandé il y a 30 min : non ; il y a 91 min : oui.
        XCTAssertFalse(ask(.unusualTime, asked: now.addingTimeInterval(-30 * 60)))
        XCTAssertTrue(ask(.unusualTime, asked: now.addingTimeInterval(-91 * 60)))
        // Annonce « Je mange » il y a moins de 90 min : non.
        XCTAssertFalse(ask(.unusualTime, announced: now.addingTimeInterval(-60 * 60)))
        XCTAssertTrue(ask(.unusualTime, announced: now.addingTimeInterval(-120 * 60)))
    }

    func testAperoAlertWindow() {
        let now = date(22)
        let low = [GlucosePoint(date: now.addingTimeInterval(40 * 60), mgdl: 78)]
        XCTAssertTrue(AnnouncedMeal.aperoAlertNeeded(predicted: low, now: now, lastApero: now.addingTimeInterval(-5 * 3600)))
        XCTAssertFalse(AnnouncedMeal.aperoAlertNeeded(predicted: low, now: now, lastApero: now.addingTimeInterval(-7 * 3600)))
        XCTAssertFalse(AnnouncedMeal.aperoAlertNeeded(predicted: low, now: now, lastApero: nil))
        let late = [GlucosePoint(date: now.addingTimeInterval(70 * 60), mgdl: 78)]
        XCTAssertFalse(AnnouncedMeal.aperoAlertNeeded(predicted: late, now: now, lastApero: now.addingTimeInterval(-5 * 3600)))
        let fine = [GlucosePoint(date: now.addingTimeInterval(40 * 60), mgdl: 95)]
        XCTAssertFalse(AnnouncedMeal.aperoAlertNeeded(predicted: fine, now: now, lastApero: now.addingTimeInterval(-3600)))
        // Apéro daté dans le futur (horloge douteuse) : ignoré.
        XCTAssertFalse(AnnouncedMeal.aperoAlertNeeded(predicted: low, now: now, lastApero: now.addingTimeInterval(3600)))
    }
}

/// v98 : journal complet de « Je mange » (parties, montée, fin).
final class AnnouncedMealJournalV98Tests: XCTestCase {
    func testOldJournalEntryDecodesWithoutNewFields() throws {
        let json = """
        [{"date":0,"type":"usual","carbs":60,"totalUnits":6,"proposedFirst":2.4,"sentFirst":2.4}]
        """
        let entries = try JSONDecoder().decode([AnnouncedMealEntry].self, from: Data(json.utf8))
        XCTAssertEqual(entries.count, 1)
        XCTAssertNil(entries[0].parts)
        XCTAssertNil(entries[0].riseSeenAt)
        XCTAssertNil(entries[0].endedAt)
        XCTAssertNil(entries[0].endReason)
        XCTAssertNil(entries[0].totalSent)
        XCTAssertNil(entries[0].enteredCarbs)
    }

    func testJournalUpdateAddsPartsAndEnd() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("announced-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let journal = AnnouncedMealJournal(fileURL: url)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        journal.append(AnnouncedMealEntry(date: start, type: .usual, carbs: 60, totalUnits: 6, proposedFirst: 2.4), now: start)
        journal.update(id: start) {
            $0.parts = ($0.parts ?? []) + [AnnouncedMealPart(date: start, units: 2.4, automatic: false)]
            $0.totalSent = 2.4
        }
        journal.update(id: start) {
            $0.parts = ($0.parts ?? []) + [AnnouncedMealPart(date: start.addingTimeInterval(1200), units: 3, automatic: true)]
            $0.totalSent = 5.4
            $0.endedAt = start.addingTimeInterval(3600)
            $0.endReason = AutoMealDosing.EndReason.complete.label
        }
        let entry = journal.entries(since: .distantPast).first
        XCTAssertEqual(entry?.parts?.count, 2)
        XCTAssertEqual(entry?.totalSent, 5.4)
        XCTAssertEqual(entry?.endReason, "dose complète envoyée")
    }
}
