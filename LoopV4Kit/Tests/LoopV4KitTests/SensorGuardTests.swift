import XCTest
@testable import LoopV4Kit

final class SensorGuardTests: XCTestCase {
    func testBolusNeedsReadingUnderFiveMinutes() {
        XCTAssertTrue(SensorGuard.allowsAutomaticBolus(glucoseAge: 35))
        XCTAssertTrue(SensorGuard.allowsAutomaticBolus(glucoseAge: 299))
        XCTAssertFalse(SensorGuard.allowsAutomaticBolus(glucoseAge: 300))
        XCTAssertFalse(SensorGuard.allowsAutomaticBolus(glucoseAge: 600))
        XCTAssertFalse(SensorGuard.allowsAutomaticBolus(glucoseAge: nil), "aucune mesure : pas de bolus")
        XCTAssertFalse(SensorGuard.allowsAutomaticBolus(glucoseAge: -3600), "mesure datée du futur : pas de bolus")
        XCTAssertTrue(SensorGuard.heldBody(glucoseAge: 7 * 60).contains("7 min"))
    }

    func testWarningOnlyWhenHighAndStale() {
        XCTAssertNil(SensorGuard.warning(glucoseAge: 9 * 60, lastGlucose: 250))
        XCTAssertEqual(SensorGuard.warning(glucoseAge: 11 * 60, lastGlucose: 250), .message)
        XCTAssertEqual(SensorGuard.warning(glucoseAge: 21 * 60, lastGlucose: 250), .messageWithBeep)
        XCTAssertNil(SensorGuard.warning(glucoseAge: 30 * 60, lastGlucose: 120), "glycémie normale : pas de bolus attendu")
        XCTAssertNil(SensorGuard.warning(glucoseAge: nil, lastGlucose: 250))
    }

    func testOpenLoopAfterTwentyMinutesOrWithoutSensor() {
        XCTAssertFalse(SensorGuard.mustOpenLoop(hasSensor: true, glucoseAge: 19 * 60))
        XCTAssertTrue(SensorGuard.mustOpenLoop(hasSensor: true, glucoseAge: 21 * 60))
        XCTAssertTrue(SensorGuard.mustOpenLoop(hasSensor: false, glucoseAge: 30), "capteur retiré : tout de suite")
        XCTAssertFalse(SensorGuard.mustOpenLoop(hasSensor: true, glucoseAge: nil), "âge inconnu : pas de bascule à tort")
    }

    // L7-T2 : trace de la garde capteur dans le journal (textes purs, heure avec le calendrier passé en paramètre).
    private var parisCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }

    private func parisDate(_ hour: Int, _ minute: Int) -> Date {
        var components = DateComponents(year: 2026, month: 12, day: 14, hour: hour, minute: minute)
        components.timeZone = TimeZone(identifier: "Europe/Paris")
        return parisCalendar.date(from: components)!
    }

    func testClockFormatsHourAndMinuteOrDash() {
        XCTAssertEqual(SensorGuard.clock(parisDate(20, 23), calendar: parisCalendar), "20:23")
        XCTAssertEqual(SensorGuard.clock(parisDate(7, 5), calendar: parisCalendar), "07:05")
        XCTAssertEqual(SensorGuard.clock(nil, calendar: parisCalendar), "—")
    }

    func testOpenLoopLineGivesLastMeasureTime() {
        XCTAssertEqual(SensorGuard.openJournalReason(lastMeasure: parisDate(20, 23), calendar: parisCalendar),
                       "Garde capteur : boucle ouverte, dernière mesure à 20:23")
        XCTAssertEqual(SensorGuard.openJournalReason(lastMeasure: nil, calendar: parisCalendar),
                       "Garde capteur : boucle ouverte, dernière mesure à —")
    }

    func testResumeLineNamesModeAndTime() {
        XCTAssertEqual(SensorGuard.resumeJournalReason(at: parisDate(20, 45), mode: .closed, calendar: parisCalendar),
                       "Capteur revenu à 20:45, retour en boucle fermée")
        XCTAssertEqual(SensorGuard.resumeJournalReason(at: parisDate(20, 45), mode: .semiClosed, calendar: parisCalendar),
                       "Capteur revenu à 20:45, retour en boucle semi-fermée")
    }

    func testSensorGuardActionsAreSilentInformationLines() {
        let opened = LoopAction.sensorGuardOpened(at: parisDate(20, 30), lastMeasure: parisDate(20, 23), calendar: parisCalendar)
        XCTAssertEqual(opened.kind, .sensorGuardOpened)
        XCTAssertEqual(opened.mode, .open)
        XCTAssertFalse(opened.simulated)
        XCTAssertFalse(opened.hasSound, "la notification de la garde sonne déjà")
        XCTAssertEqual(opened.reason, "Garde capteur : boucle ouverte, dernière mesure à 20:23")
        XCTAssertEqual(opened.summary, "Passage en boucle ouverte (garde capteur)")

        let resumed = LoopAction.sensorGuardResumed(at: parisDate(20, 45), mode: .closed, calendar: parisCalendar)
        XCTAssertEqual(resumed.kind, .sensorGuardResumed)
        XCTAssertEqual(resumed.reason, "Capteur revenu à 20:45, retour en boucle fermée")
        XCTAssertFalse(resumed.hasSound)
        XCTAssertFalse(resumed.reason.contains(" – ") || resumed.reason.contains(" - "), "aucun tiret séparateur")
    }
}
