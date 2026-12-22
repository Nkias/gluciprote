import XCTest
@testable import LoopV4Kit

final class AutoMealCardTextTests: XCTestCase {
    private func entry(_ remainder: AutoMealEntry.Remainder) -> AutoMealEntry {
        AutoMealEntry(firstPartUnits: 0.7, sentUnits: 13, plannedUnits: 13, remainder: remainder)
    }

    func testTitleAndFirstPart() {
        let e = AutoMealEntry(firstPartUnits: 0.7, sentUnits: 0.7, plannedUnits: 13, remainder: .waiting(units: 12.3, seconds: 20))
        XCTAssertEqual(AutoMealCardText.title(e), "Repas saisi : 0,7 U envoyés sur 13 U")
        XCTAssertEqual(AutoMealCardText.firstPart(e), "Part automatique avant la saisie : 0,7 U")
        XCTAssertEqual(AutoMealCardText.status(e.remainder), "Envoi de 12,3 U dans 20 s")
    }

    func testTitleDistinguishesPendingUnits() {
        let mixed = AutoMealEntry(firstPartUnits: 0.7, sentUnits: 13, plannedUnits: 13, remainder: .sending(units: 12.3), pendingUnits: 12.3)
        XCTAssertEqual(AutoMealCardText.title(mixed), "Repas saisi : 0,7 U envoyés et 12,3 U en cours d'envoi sur 13 U")
        let onlyPending = AutoMealEntry(firstPartUnits: 0, sentUnits: 12.3, plannedUnits: 13, remainder: .sending(units: 12.3), pendingUnits: 12.3)
        XCTAssertEqual(AutoMealCardText.title(onlyPending), "Repas saisi : 12,3 U en cours d'envoi sur 13 U")
        let delivered = AutoMealEntry(firstPartUnits: 0.7, sentUnits: 13, plannedUnits: 13, remainder: .sent(units: 12.3))
        XCTAssertEqual(AutoMealCardText.title(delivered), "Repas saisi : 13 U envoyés sur 13 U")
        let invalid = AutoMealEntry(firstPartUnits: 0.7, sentUnits: 1, plannedUnits: 13, remainder: .none, pendingUnits: -3)
        XCTAssertEqual(AutoMealCardText.title(invalid), "Repas saisi : 1 U envoyés sur 13 U")
    }

    func testStatuses() {
        XCTAssertEqual(AutoMealCardText.status(.sending(units: 12.3)), "Envoi de 12,3 U en cours")
        XCTAssertEqual(AutoMealCardText.status(.sent(units: 12.3)), "Reste de 12,3 U envoyé")
        XCTAssertNil(AutoMealCardText.status(.none))
        let refused = AutoMealCardText.status(.refused(reason: "glycémie trop basse"))
        XCTAssertEqual(refused, "Reste refusé : glycémie trop basse. Rien n'est parti")
        XCTAssertTrue(AutoMealCardText.status(.uncertain(units: 5))?.contains("vérifier la pompe") == true)
    }

    func testButtonLockedWhileSending() {
        XCTAssertFalse(AutoMealCardText.canSendRemainder(.waiting(units: 1, seconds: nil)))
        XCTAssertFalse(AutoMealCardText.canSendRemainder(.sending(units: 1)))
        XCTAssertFalse(AutoMealCardText.canSendRemainder(.uncertain(units: 1)))
        XCTAssertTrue(AutoMealCardText.canSendRemainder(.refused(reason: "x")))
    }

    func testJournalLabelsPerPath() {
        let date = Date(timeIntervalSince1970: 1_000_000)
        func action(_ path: LoopAction.Path?, _ kind: LoopAction.Kind = .mealDose) -> LoopAction {
            LoopAction(date: date, kind: kind, mode: .closed, simulated: false, units: 12.3, reason: "r", path: path)
        }
        XCTAssertEqual(action(.remainderRequested).summary, "Dose de repas de 12,3 U (reste demandé)")
        XCTAssertEqual(action(.automaticPart).summary, "Dose de repas de 12,3 U (part automatique)")
        XCTAssertEqual(action(.enteredMeal).summary, "Dose de repas de 12,3 U (repas saisi)")
        XCTAssertEqual(action(nil).summary, "Dose de repas de 12,3 U")
        XCTAssertEqual(action(.enteredMeal, .bolusFailed).summary, "Dose de 12,3 U non envoyée (repas saisi) : rien n'est parti")
    }

    func testTakenOverLineAndTolerantDecoding() throws {
        let line = LoopAction.enteredMealTakenOver(date: Date(timeIntervalSince1970: 1_000_000), mode: .closed, carbs: 65.7)
        XCTAssertEqual(line.summary, "Repas saisi repris par le repas automatique")
        XCTAssertNil(line.units)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var old = try JSONSerialization.jsonObject(with: encoder.encode(line)) as! [String: Any]
        old.removeValue(forKey: "path")
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let back = try decoder.decode(LoopAction.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(back.path)
    }

    /// V103 : la carte décompte seconde par seconde, puis dit ce que Loop attend.
    func testWaitingCountsDown() {
        let waiting = AutoMealEntry.Remainder.waiting(units: 5, seconds: 12)
        XCTAssertEqual(AutoMealCardText.ticking(waiting, elapsed: 0), waiting)
        XCTAssertEqual(AutoMealCardText.ticking(waiting, elapsed: 3.4), .waiting(units: 5, seconds: 9))
        XCTAssertEqual(AutoMealCardText.ticking(waiting, elapsed: 12), .waiting(units: 5, seconds: nil))
        XCTAssertEqual(AutoMealCardText.ticking(.sent(units: 5), elapsed: 3), .sent(units: 5))
        XCTAssertEqual(AwaitedMealRemainderPolicy.countdown, 12)
    }

    /// Après les 12 s, la carte dit la vraie raison ; pendant le décompte, seulement les secondes.
    func testWaitingSaysTheRealReason() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), paris = TimeZone(identifier: "Europe/Paris")!   // 9 h à Paris
        func reason(_ d: AwaitedMealRemainderPolicy.Decision, announcing: Bool = false, end: Date? = nil) -> String? {
            AwaitedMealRemainderPolicy.waitReason(d, announcing: announcing, estimatedBolusEnd: end, now: now, timeZone: paris)
        }
        let end = now.addingTimeInterval(420)
        XCTAssertEqual(reason(.waitForBolus, end: end), "attend la fin du bolus en cours, vers \(LoopActions.time(end, paris))")
        XCTAssertEqual(reason(.waitForBolus), "attend la fin du bolus en cours")
        XCTAssertEqual(reason(.waitForBolus, end: now.addingTimeInterval(-60)), "attend la fin du bolus en cours", "heure passée : pas affichée")
        XCTAssertEqual(reason(.wait), "attend la prévision de Loop qui contient ce repas")
        XCTAssertNotEqual(reason(.wait, announcing: true), reason(.wait))
        XCTAssertNil(reason(.judge)); XCTAssertNil(reason(.countdown))
        XCTAssertEqual(AutoMealCardText.status(.waiting(units: 5, seconds: nil), waitReason: reason(.wait)),
                       "Envoi de 5 U : attend la prévision de Loop qui contient ce repas")
        XCTAssertEqual(AutoMealCardText.status(.waiting(units: 5, seconds: 3), waitReason: "x"), "Envoi de 5 U dans 3 s")
        XCTAssertFalse(AutoMealCardText.isSettled(.waiting(units: 5, seconds: nil)))
        XCTAssertTrue(AutoMealCardText.isSettled(.refused(reason: "")))
    }
}
