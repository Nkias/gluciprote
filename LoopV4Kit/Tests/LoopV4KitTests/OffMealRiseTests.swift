import XCTest
@testable import LoopV4Kit

final class OffMealRiseTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        // Mercredi 2 décembre 2026 : jour ouvré.
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: hour, minute: minute))!
    }

    private func habit(_ moment: MealMoment, hour: Int, carbs: Double) -> MealHabit {
        MealHabit(moment: moment, dayKind: .workday, usualStart: DateComponents(hour: hour, minute: 0),
                  estimatedCarbs: carbs, usualRise: 60, knownMeals: 40, insufficientHistory: false)
    }

    private var habits: [MealHabit] {
        [habit(.breakfast, hour: 8, carbs: 40), habit(.lunch, hour: 12, carbs: 60), habit(.dinner, hour: 20, carbs: 70)]
    }

    private func decide(mode: LoopMode, at time: Date, alert: MealAlert? = .unusualTime, active: Bool = false,
                        asked: Date? = nil, habits given: [MealHabit]? = nil,
                        glucose: Double? = 400, iob: Double? = 0) -> OffMealRise.Action {
        OffMealRise.decide(alert: alert, mode: mode, now: time, timeZone: paris, autoMealActive: active,
                           lastAsked: asked, lastAnnounced: nil, habits: given ?? habits, carbRatio: 10,
                           glucose: glucose, target: 100, sensitivity: 50, insulinOnBoard: iob)
    }

    func testClosedStartsPrudentMealWithSmallestEstimateAndNearestMoment() {
        // 17 h : le dîner (20 h) est le repas habituel le plus proche ; estimation la plus petite : 40 g / 10 = 4 U.
        XCTAssertEqual(decide(mode: .closed, at: date(17)),
                       .startMeal(OffMealRise.Plan(moment: .dinner, units: 4)))
        XCTAssertEqual(decide(mode: .closed, at: date(10)),
                       .startMeal(OffMealRise.Plan(moment: .breakfast, units: 4)))
    }

    func testSemiClosedAndOpenKeepTheQuestion() {
        XCTAssertEqual(decide(mode: .semiClosed, at: date(17)), .askSnack)
        XCTAssertEqual(decide(mode: .open, at: date(17)), .askSnack)
    }

    func testNightNothingInEveryMode() {
        for mode in [LoopMode.closed, .semiClosed, .open] {
            for hour in [0, 3, 5] { XCTAssertEqual(decide(mode: mode, at: date(hour)), .nothing) }
        }
    }

    func testNothingWhenMealActiveSpacingOrOtherAlert() {
        XCTAssertEqual(decide(mode: .closed, at: date(17), active: true), .nothing)
        XCTAssertEqual(decide(mode: .closed, at: date(17), asked: date(16)), .nothing)
        XCTAssertEqual(decide(mode: .closed, at: date(17), alert: .riseTooStrong), .nothing)
        XCTAssertEqual(decide(mode: .closed, at: date(17), alert: nil), .nothing)
    }

    func testClosedWithoutEstimateSendsNothingAndSaysWhy() {
        XCTAssertEqual(decide(mode: .closed, at: date(17), habits: []), .cannotStart(OffMealRise.noEstimateReason))
        let text = OffMealRise.notStartedText(OffMealRise.noEstimateReason)
        XCTAssertTrue(text.contains("Aucune insuline envoyée"))
    }

    func testUnreadableCarbRatioGivesNoPlan() {
        for ratio in [0.0, -5, .nan, .infinity] {
            XCTAssertNil(OffMealRise.prudentPlan(habits: habits, carbRatio: ratio, now: date(17), timeZone: paris))
        }
    }

    func testSmallestEstimateIsRoundedDownAndIgnoresInvalidEstimates() {
        let list = [habit(.lunch, hour: 12, carbs: .nan), habit(.dinner, hour: 20, carbs: 0), habit(.breakfast, hour: 8, carbs: 47)]
        let plan = OffMealRise.prudentPlan(habits: list, carbRatio: 10, now: date(17), timeZone: paris)
        XCTAssertEqual(plan?.moment, .dinner)
        XCTAssertEqual(plan?.units, AutoMealDosing.roundDown(4.7))
    }

    func testInformationTexts() {
        XCTAssertEqual(OffMealRise.startedText(units: 4),
                       "Montée hors repas : un repas automatique prudent a démarré (4 U au plus). Saisis ce que tu manges pour ajuster.")
        XCTAssertTrue(OffMealRise.startedText(units: 3.5).contains("3,5 U"))
        XCTAssertFalse(OffMealRise.startedText(units: 4).contains("—"))
    }

    func testSnackQuestionActionHasSimpleTitleAndNoDelivery() {
        let action = LoopAction(date: date(17), kind: .snackQuestion, mode: .semiClosed, simulated: false,
                                reason: OffMealRise.questionJournalText)
        XCTAssertEqual(action.title, "Montée hors repas : apéro ou goûter ?")
        XCTAssertFalse(action.body(timeZone: paris).contains("—"))
    }

    private func proposal(mode: LoopMode, locks: [SafetyLock]?) -> BolusProposal {
        var proposal = BolusProposal(date: date(12), kind: .enteredMeal, units: 4, glucose: 150, reason: "", mode: mode,
                                     simulated: false, validUntil: date(13))
        proposal.overriddenLocks = locks
        proposal.lockDetails = locks == nil ? nil : "glycémie sous 120"
        return proposal
    }

    func testClosedLockWinsWithoutSendAnyway() {
        let closed = proposal(mode: .closed, locks: [.lowGlucose])
        XCTAssertTrue(closed.lockWins)
        XCTAssertEqual(closed.lockWinsMessage, "Aucune insuline envoyée : glycémie sous 120.")
    }

    func testSemiClosedAndOpenKeepSendAnyway() {
        for mode in [LoopMode.semiClosed, .open] {
            XCTAssertFalse(proposal(mode: mode, locks: [.lowGlucose]).lockWins)
        }
        XCTAssertFalse(proposal(mode: .closed, locks: nil).lockWins)
        XCTAssertFalse(proposal(mode: .closed, locks: []).lockWins)
    }

    func testClosedTotalBoundedByGlucoseAndInsulinOnBoard() {
        // (250 − 100) ÷ 50 − 1 = 2 U : sous l'estimation prudente de 4 U.
        XCTAssertEqual(decide(mode: .closed, at: date(17), glucose: 250, iob: 1),
                       .startMeal(OffMealRise.Plan(moment: .dinner, units: 2)))
        // Aucune marge : rien ne part, la raison est dite.
        XCTAssertEqual(decide(mode: .closed, at: date(17), glucose: 140, iob: 1), .cannotStart(OffMealRise.noMarginReason))
        XCTAssertEqual(decide(mode: .closed, at: date(17), glucose: nil), .cannotStart(OffMealRise.unknownDataReason))
        XCTAssertEqual(decide(mode: .closed, at: date(17), iob: nil), .cannotStart(OffMealRise.unknownDataReason))
    }

    func testNoClosedStartBetweenSixAndSeven() {
        // Sans habitude de petit-déjeuner : refus prudent de 6 h à 7 h. Habitude 8 h : refus avant 7 h 15.
        let lunchOnly = [habit(.lunch, hour: 12, carbs: 60)]
        XCTAssertEqual(decide(mode: .closed, at: date(6, 30), habits: lunchOnly), .cannotStart(OffMealRise.wakeReason))
        XCTAssertEqual(decide(mode: .closed, at: date(6, 30)), .cannotStart(OffMealRise.beforeBreakfastReason))
        XCTAssertEqual(decide(mode: .semiClosed, at: date(6, 30)), .askSnack)
        if case .startMeal = decide(mode: .closed, at: date(7), habits: lunchOnly) {} else { XCTFail("7 h : départ permis") }
        if case .startMeal = decide(mode: .closed, at: date(7, 20)) {} else { XCTFail("7 h 20, habitude 8 h : permis") }
    }

    func testBreakfastFollowsHabitsWeekdayAndWeekend() {
        func at(_ day: Int, _ h: Int, _ m: Int) -> Date {
            var c = Calendar(identifier: .gregorian); c.timeZone = paris
            return c.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
        }
        func breakfast(_ kind: DayKind, _ h: Int, _ m: Int) -> MealHabit {
            MealHabit(moment: .breakfast, dayKind: kind, usualStart: DateComponents(hour: h, minute: m),
                      estimatedCarbs: 40, usualRise: 60, knownMeals: 40, insufficientHistory: false)
        }
        let known = [breakfast(.workday, 6, 40), breakfast(.weekend, 9, 0)]
        func guarded(_ now: Date, _ list: [MealHabit]) -> Result<Double, OffMealRise.Refusal> {
            OffMealRise.guardedUnits(estimate: 4, glucose: 300, target: 100, sensitivity: 50, insulinOnBoard: 0,
                                     now: now, timeZone: paris, habits: list)
        }
        // Mercredi 2 : 6 h 40 avec habitude 6 h 40 passe.
        XCTAssertEqual(guarded(at(2, 6, 40), known), .success(4))
        // Samedi 5 : 6 h 30 avec habitude 9 h refusé, 9 h passe.
        XCTAssertEqual(guarded(at(5, 6, 30), known), .failure(.init(OffMealRise.beforeBreakfastReason)))
        XCTAssertEqual(guarded(at(5, 9, 0), known), .success(4))
        // Avant la fenêtre (6 h 40 - 45 min = 5 h 55) : 6 h 0 passe en semaine, 7 h 59 refusé le samedi.
        XCTAssertEqual(guarded(at(2, 6, 0), known), .success(4))
        XCTAssertEqual(guarded(at(5, 7, 59), known), .failure(.init(OffMealRise.beforeBreakfastReason)))
        // Sans habitude : refus prudent de 6 h à 7 h, départ à 7 h.
        XCTAssertEqual(guarded(at(2, 6, 40), []), .failure(.init(OffMealRise.wakeReason)))
        XCTAssertEqual(guarded(at(2, 7, 0), []), .success(4))
        // Habitude peu fiable (moins de 30 repas) : prudent.
        var weak = known; weak[0].insufficientHistory = true
        XCTAssertEqual(guarded(at(2, 6, 40), weak), .failure(.init(OffMealRise.wakeReason)))
    }

    func testOffMealEpisodeNeedsFreshRiseForEachPartAndStopsOnNoRise() {
        let t0 = date(17)
        var e = AutoMealEpisode(moment: .dinner, mealTime: t0, start: t0, estimatedUnits: 8, baselineGlucose: 200)
        e.offMeal = true
        // Montée forte et continue mais déjà présente au départ : pente ignorée, aucun envoi sans +15.
        let flat = (0...3).map { GlucosePoint(date: t0.addingTimeInterval(Double($0) * 300), mgdl: 200 + Double($0) * 4) }
        let now = t0.addingTimeInterval(15 * 60)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: flat, now: now, timeZone: paris), .wait)
        let after1h = t0.addingTimeInterval(3600)
        XCTAssertEqual(AutoMealDosing.next(e, glucose: [GlucosePoint(date: after1h, mgdl: 212)], now: after1h, timeZone: paris),
                       .end(.noRise))
        // +15 depuis le départ : une part ; la suivante exige +15 depuis cet envoi.
        let up = [GlucosePoint(date: now, mgdl: 216)]
        XCTAssertEqual(AutoMealDosing.next(e, glucose: up, now: now, timeZone: paris), .send(5))
        e.lastSendGlucose = 216
        e.lastSend = now.addingTimeInterval(-20 * 60)
        e.riseSeen = true
        XCTAssertEqual(AutoMealDosing.next(e, glucose: up, now: now, timeZone: paris), .wait)
        let up2 = [GlucosePoint(date: now, mgdl: 231)]
        XCTAssertEqual(AutoMealDosing.next(e, glucose: up2, now: now, timeZone: paris), .send(5))
    }
}

extension OffMealRiseTests {
    func testOffMealPilotRoutesOnlyTheClosedCustomStart() {
        for pilot in AutomaticAlgorithm.allCases {
            for mode in LoopMode.allCases {
                let plan = decide(mode: mode, at: date(17))
                let routed = OffMealRise.routed(plan, algorithm: pilot)
                if mode != .closed {
                    XCTAssertEqual(routed, .askSnack)
                } else if pilot == .custom {
                    guard case .startMeal = routed else { return XCTFail("Départ attendu pour le pilote sur mesure") }
                } else {
                    guard case .cannotStart(let why) = routed else { return XCTFail("Refus attendu") }
                    XCTAssertTrue(why.contains(pilot.title))
                }
                XCTAssertEqual(OffMealRise.routed(decide(mode: mode, at: date(3)), algorithm: pilot), .nothing)
                XCTAssertEqual(OffMealRise.routed(.cannotStart("déjà refusé"), algorithm: pilot), .cannotStart("déjà refusé"))
            }
        }
    }

    func testOffMealPilotRecheckedAfterRestartAndBeforeDispatch() throws {
        let now = date(17)
        var episode = AutoMealEpisode(moment: .dinner, mealTime: now, start: now, estimatedUnits: 1, baselineGlucose: 110)
        episode.offMeal = true
        var item = BolusProposal(date: now, kind: .enteredMeal, units: 1, glucose: 110, reason: "essai",
                                 mode: .closed, simulated: true)
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        let oldData = try encoder.encode(item)
        XCTAssertNil(try decoder.decode(BolusProposal.self, from: oldData).requiresCustomMealPilot)
        item.requiresCustomMealPilot = true
        let restored = try decoder.decode(AutoMealEpisode.self, from: encoder.encode(episode))
        let pending = try decoder.decode(BolusProposal.self, from: encoder.encode(item))
        XCTAssertEqual(restored.offMeal, true)
        XCTAssertEqual(pending.requiresCustomMealPilot, true)
        for pilot in AutomaticAlgorithm.allCases {
            for mode in LoopMode.allCases {
                for required in [episode.offMeal, restored.offMeal, pending.requiresCustomMealPilot] {
                    let why = OffMealRise.pilotMismatch(requiresCustom: required == true, algorithm: pilot, mode: mode)
                    XCTAssertEqual(why == nil, pilot == .custom && mode == .closed)
                }
                XCTAssertNil(OffMealRise.pilotMismatch(requiresCustom: false, algorithm: pilot, mode: mode))
            }
        }
    }
}

extension OffMealRiseTests {
    func testOnlyAdmittedGesturesAreDistinctFromAutomaticParts() {
        for pilot in AutomaticAlgorithm.allCases {
            for mode in [LoopMode.semiClosed, .closed] {
                for origin in [DoseOrigin.sendRemainder, .aboutToEat, .enteredMeal] {
                    let required = OffMealRise.needsCustomPilot(detected: true, habitualReminder: false, resumed: true, origin: origin)
                    XCTAssertFalse(required)
                    XCTAssertNil(OffMealRise.pilotMismatch(requiresCustom: required, algorithm: pilot, mode: mode))
                    XCTAssertTrue(OffMealRise.needsCustomPilot(detected: true, habitualReminder: false, resumed: false, origin: origin))
                }
            }
        }
        for origin in [nil, DoseOrigin.automaticMealPart, .automaticCorrection] {
            XCTAssertTrue(OffMealRise.needsCustomPilot(detected: true, habitualReminder: false, resumed: true, origin: origin))
            XCTAssertTrue(OffMealRise.needsCustomPilot(detected: false, habitualReminder: true, resumed: true, origin: origin))
        }
    }

    func testRestoredReminderRetainsPilotRestriction() throws {
        let now = date(17)
        var meal = AutoMealEpisode(moment: .dinner, mealTime: now, start: now, estimatedUnits: 1, baselineGlucose: 110)
        meal.habitualReminder = true
        let restored = try JSONDecoder().decode(AutoMealEpisode.self, from: JSONEncoder().encode(meal))
        XCTAssertEqual(restored.habitualReminder, true)
        XCTAssertNil(restored.offMeal)
    }
}
