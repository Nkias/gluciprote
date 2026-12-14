import XCTest
@testable import LoopV4Kit

/// Chemin marqué manuel jusqu'à la pompe (points 14, 58 à 62) : origine, plafonds, Face ID, nuit, porte du reste.
final class UserDoseGateTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: hour, minute: minute))!
    }

    private func verdict(_ origin: DoseOrigin = .enteredMeal, mode: LoopMode = .closed, units: Double, maxBolus: Double? = 30,
                         iob: Double? = 2, glucose: Double? = 150, forecast: Double? = 120,
                         confirmed: Bool = false) -> UserDoseGate.Verdict {
        UserDoseGate.evaluate(origin: origin, mode: mode, units: units, maxBolus: maxBolus, insulinOnBoard: iob,
                              glucose: glucose, forecastMinimum: forecast, faceIDConfirmed: confirmed)
    }

    func testEnteredMealOfTwelveUnitsIsAllowedInOneSend() {
        XCTAssertEqual(verdict(units: 12), .allowed)
        XCTAssertFalse(DoseOrigin.enteredMeal.exceedsSingleSend(units: 12))
    }

    func testAutomaticPartOfSevenUnitsExceedsTheFiveUnitStep() {
        XCTAssertFalse(DoseOrigin.automaticMealPart.exceedsSingleSend(units: 5))
        XCTAssertTrue(DoseOrigin.automaticMealPart.exceedsSingleSend(units: 7))
        guard case .refused = verdict(.automaticMealPart, units: 5) else { return XCTFail("une partie automatique n'est pas une décision") }
    }

    func testCeilingOfTwentyFiveUnitsBounds() {
        XCTAssertEqual(verdict(units: 25), .allowed)
        guard case .refused = verdict(units: 25.1) else { return XCTFail("25,1 U doit être refusé") }
        guard case .refused = verdict(units: 0) else { return XCTFail("0 U doit être refusé") }
        guard case .refused = verdict(units: .nan) else { return XCTFail("NaN doit être refusé") }
    }

    func testMaximumBolusOfLoopAndUnreadable() {
        XCTAssertEqual(verdict(units: 10, maxBolus: 10), .allowed)
        guard case .refused = verdict(units: 10.1, maxBolus: 10) else { return XCTFail() }
        guard case .refused = verdict(units: 5, maxBolus: nil) else { return XCTFail("bolus maximum illisible") }
    }

    func testOnlyClosedMode() {
        guard case .refused = verdict(mode: .semiClosed, units: 5) else { return XCTFail() }
        guard case .refused = verdict(mode: .open, units: 5) else { return XCTFail() }
    }

    func testFaceIDBoundsAndConfirmation() {
        XCTAssertEqual(verdict(units: 5, iob: 18), .allowed)
        guard case .needsFaceID(let high) = verdict(units: 5, iob: 18.1) else { return XCTFail() }
        XCTAssertEqual(high, [.highInsulinOnBoard])
        XCTAssertEqual(verdict(units: 5, iob: 18.1, confirmed: true), .allowed)
        XCTAssertEqual(verdict(units: 5, glucose: 90), .allowed)
        guard case .needsFaceID = verdict(units: 5, glucose: 89) else { return XCTFail() }
        XCTAssertEqual(verdict(units: 5, forecast: 70), .allowed)
        guard case .needsFaceID = verdict(units: 5, forecast: 69) else { return XCTFail() }
        XCTAssertEqual(verdict(units: 5, forecast: nil), .allowed)
    }

    func testUnknownInsulinOnBoardOrGlucoseNeedsFaceID() {
        guard case .needsFaceID = verdict(units: 5, iob: nil) else { return XCTFail() }
        guard case .needsFaceID = verdict(units: 5, glucose: nil) else { return XCTFail() }
    }

    func testOriginOfProposal() {
        var proposal = BolusProposal(date: date(12), kind: .enteredMeal, units: 12, glucose: 150, reason: "x", mode: .closed,
                                     simulated: false, validUntil: date(13))
        XCTAssertEqual(UserDoseGate.origin(of: proposal, isCorrection: false), .automaticMealPart)
        XCTAssertEqual(UserDoseGate.origin(of: proposal, isCorrection: true), .automaticCorrection)
        proposal.unitsIndicated = true
        XCTAssertEqual(UserDoseGate.origin(of: proposal, isCorrection: false), .enteredMeal)
        proposal.origin = .sendRemainder
        XCTAssertEqual(UserDoseGate.origin(of: proposal, isCorrection: false), .sendRemainder)
    }

    func testForecastMinimumLooksFourHoursAhead() {
        let now = date(12)
        let points = [GlucosePoint(date: now.addingTimeInterval(600), mgdl: 140),
                      GlucosePoint(date: now.addingTimeInterval(3600), mgdl: 65),
                      GlucosePoint(date: now.addingTimeInterval(5 * 3600), mgdl: 40),
                      GlucosePoint(date: now.addingTimeInterval(900), mgdl: .nan)]
        XCTAssertEqual(UserDoseGate.forecastMinimum(points, now: now), 65)
        XCTAssertNil(UserDoseGate.forecastMinimum([], now: now))
    }

    func testNightBlocksOnlyWhatLeavesAlone() {
        for (h, m, blocked) in [(0, 0, true), (5, 59, true), (6, 0, false), (23, 59, false)] {
            let auto = AutoSendRecheck.refusal(mode: .closed, isCorrection: true, pumpPiloted: true, glucoseAge: 60,
                                               now: date(h, m), timeZone: paris)
            let user = AutoSendRecheck.refusal(mode: .closed, isCorrection: true, pumpPiloted: true, glucoseAge: 60,
                                               now: date(h, m), timeZone: paris, userDecision: true)
            XCTAssertEqual(auto == .night, blocked, "\(h)h\(m) automatique")
            XCTAssertNil(user, "\(h)h\(m) décision de l'utilisateur")
        }
    }

    func testUserDecisionKeepsStaleSensorBlock() {
        let r = AutoSendRecheck.refusal(mode: .closed, isCorrection: true, pumpPiloted: true, glucoseAge: 3600,
                                        now: date(12), timeZone: paris, userDecision: true)
        XCTAssertEqual(r, .sensorStale)
    }

    func testRemainderGateTwoRequestsThirteenSecondsApartSendOnce() {
        var gate = RemainderGate()
        XCTAssertTrue(gate.begin(uptime: 1000))
        XCTAssertFalse(gate.begin(uptime: 1013))
        XCTAssertTrue(gate.isBusy(uptime: 1013))
        gate.finish()
        XCTAssertTrue(gate.begin(uptime: 1014))
    }

    func testRemainderGateReleasesAfterTimeout() {
        var gate = RemainderGate()
        XCTAssertTrue(gate.begin(uptime: 1000))
        XCTAssertFalse(gate.begin(uptime: 1000 + RemainderGate.timeout - 1))
        XCTAssertTrue(gate.begin(uptime: 1000 + RemainderGate.timeout))
    }

    func testTakeOverEnteredUsesRemainderFormula() {
        // Rejeu d'un cas réel : 13 U au total (130 g, ratio 10), 0,7 U partis : 12,3 U en un seul envoi.
        let r = EnteredMealRemainderPolicy.compute(carbs: 130, carbRatio: 10, startGlucose: 110, target: 110, sensitivity: 50,
                                                   startInsulinOnBoard: 0, currentInsulinOnBoard: 0.7, alreadySent: 0.7,
                                                   forecastMinimum: 120, maxBolus: 30)
        XCTAssertEqual(r.remaining, 12.3, accuracy: 1e-9)
        XCTAssertFalse(DoseOrigin.enteredMeal.exceedsSingleSend(units: r.remaining))
        XCTAssertFalse(DoseOrigin.sendRemainder.exceedsSingleSend(units: 12.3))
    }
}
