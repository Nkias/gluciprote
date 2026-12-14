import XCTest
@testable import LoopV4Kit

/// Textes du mode de boucle, des « piloté par » et de « Dernier bolus » (points 21, 36, 37, 38).
final class LoopModeTextsTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testClosedBannerHasTheThreeSentences() {
        XCTAssertEqual(LoopModeTexts.closedBannerLines, [
            "Loop règle la basale tout seul.", "Au-dessus de 190, il envoie seul une correction.",
            "Il ne fait jamais le bolus d'un repas : pour manger, touche « Je mange »."])
        if !AutomaticBolus.allowed {
            XCTAssertEqual(LoopMode.closed.realDetails, LoopModeTexts.closedBannerLines)
        }
    }

    func testDecisionsLabelsAreDistinct() {
        XCTAssertEqual(LoopModeBanner.pilotPrefix, "Décisions : ")
        XCTAssertEqual(LoopModeTexts.pumpCommandedByLabel, "Pompe commandée par")
        XCTAssertTrue(LoopModeTexts.decisionsName(.custom).contains("réelles"))
        XCTAssertTrue(LoopModeBanner.isPilotLine(LoopModeBanner.pilotPrefix + "x"))
    }

    func testLastBolusToday() {
        XCTAssertEqual(LoopModeTexts.lastBolusValue(units: 3.95, date: date(11, 6, 37), now: date(11, 7, 0), timeZone: paris),
                       "06:37 · 3,95 U")
    }

    func testLastBolusYesterdayThenNoneToday() {
        XCTAssertEqual(LoopModeTexts.lastBolusValue(units: 3.95, date: date(10, 22, 49), now: date(11, 7, 0), timeZone: paris),
                       "hier 22:49 · 3,95 U, aucun aujourd'hui")
    }

    func testNoBolusAtAll() {
        XCTAssertEqual(LoopModeTexts.lastBolusValue(units: nil, date: nil, now: date(11, 7, 0), timeZone: paris), "aucun aujourd'hui")
    }

    func testSensorOpenLineAndBanner() {
        let line = LoopModeTexts.sensorOpenLine(silentMinutes: 25, resumeAt: date(11, 8, 15), timeZone: paris)
        XCTAssertEqual(line, "Boucle ouverte d'office : capteur sans mesure depuis 25 min. Retour en fermée automatique dès 3 mesures régulières (vers 08:15).")
        let guardOpen = LoopModeBanner.SensorGuardOpen(silentMinutes: 25, resumeAt: nil, previousMode: .closed)
        let banner = LoopModeBanner.make(mode: .open, pumpSimulated: false, automaticDeliveryAllowed: true,
                                         cut: nil, now: date(11, 8, 0), timeZone: paris, sensorGuard: guardOpen)
        XCTAssertEqual(banner.resumeButton, "Revenir en fermée")
        XCTAssertFalse(banner.lines.joined().contains("PDM"))
        XCTAssertTrue(banner.lines.first?.hasPrefix("Boucle ouverte d'office : capteur sans mesure depuis 25 min.") == true)
        let plain = LoopModeBanner.make(mode: .open, pumpSimulated: false, automaticDeliveryAllowed: true, cut: nil, now: date(11, 8, 0))
        XCTAssertNil(plain.resumeButton)
    }
}
