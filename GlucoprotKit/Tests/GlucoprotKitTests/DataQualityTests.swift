import XCTest
@testable import GlucoprotKit

final class DataQualityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    private func reading(_ ago: TimeInterval, _ source: GlucoseReading.Source) -> GlucoseReading {
        GlucoseReading(date: now.addingTimeInterval(-ago), mgdl: 100 + ago / 60, source: source)
    }

    func testObservedAndManualAreSeparated() {
        let readings = [reading(600, .libre), reading(60, .manual)]
        let sensor = DataQuality.lastSensor(readings, now: now)
        XCTAssertEqual(sensor.status, .observed)
        XCTAssertEqual(sensor.date, now.addingTimeInterval(-600))
        XCTAssertEqual(sensor.value, 110)
        let finger = DataQuality.lastFinger(readings, now: now)
        XCTAssertEqual(finger.status, .manual)
        XCTAssertEqual(finger.value, 101)
    }

    func testMissingStaysMissing() {
        let value = DataQuality.lastSensor([reading(60, .manual), reading(-600, .loop)], now: now)
        XCTAssertEqual(value.status, .unavailable)
        XCTAssertNil(value.value)
        XCTAssertNil(value.date)
    }

    func testInsulinOnBoardNeverEstimated() {
        XCTAssertNil(DataQuality.insulinOnBoard(nil).value)
        XCTAssertEqual(DataQuality.insulinOnBoard(nil).status, .unavailable)
        let value = DataQuality.insulinOnBoard(-0.4)
        XCTAssertEqual(value.value, 0)
        XCTAssertEqual(value.status, .computedByLoop)
        XCTAssertNil(value.date)
    }

    func testForecastIsLabelledAndOnlyWhenFresh() {
        let mgdl = (0..<40).map { Double(100 + $0) }
        let fresh = DataQuality.forecast((now.addingTimeInterval(-300), 300, mgdl), now: now)
        XCTAssertEqual(fresh.map(\.value), [107, 113, 125])
        XCTAssertTrue(fresh.allSatisfy { $0.status == .loopForecast })
        XCTAssertEqual(DataStatus.loopForecast.label, "Prévision de Loop, non garantie")
        for curve in [(now.addingTimeInterval(-901), 300.0, mgdl), (now.addingTimeInterval(60), 300, mgdl)] {
            XCTAssertTrue(DataQuality.forecast(curve, now: now).allSatisfy { $0.value == nil && $0.status == .unavailable })
        }
        XCTAssertNil(DataQuality.forecast((now, 300, [100, 101]), now: now)[0].value)
        XCTAssertNil(DataQuality.forecast(nil, now: now)[0].value)
    }

    // MARK: Corrections de la reprise

    /// Loop calcule l'insuline active pour l'instant de la demande : cet instant est montré, rien d'autre.
    func testInsulinOnBoardCarriesTheRequestTime() {
        let asked = now.addingTimeInterval(-2)
        let value = DataQuality.insulinOnBoard(1.25, askedAt: asked)
        XCTAssertEqual(value.value, 1.25)
        XCTAssertEqual(value.date, asked)
        XCTAssertEqual(value.dateRole, "Demandée à Loop le")
        XCTAssertEqual(value.status, .computedByLoop)
        XCTAssertNil(DataQuality.insulinOnBoard(.nan, askedAt: asked).value)
        XCTAssertNil(DataQuality.insulinOnBoard(nil, askedAt: asked).date)
    }

    /// Les périodes sans mesure vont jusqu'à maintenant : une interruption en cours est listée et dite en cours.
    func testGapsRunUntilNowAndFlagTheOngoingOne() {
        let readings = stride(from: 7200.0, through: 3600, by: -300).map { reading($0, .loop) }
        let gaps = DataQuality.gaps(readings, now: now)
        XCTAssertEqual(gaps.count, 2)
        XCTAssertEqual(gaps[0], .init(start: now.addingTimeInterval(-3600), end: now, startsBeforeWindow: false, ongoing: true))
        XCTAssertEqual(gaps[1], .init(start: now.addingTimeInterval(-14 * 86_400), end: now.addingTimeInterval(-7200),
                                      startsBeforeWindow: true, ongoing: false))
        // En cours : « Depuis le …, aucune mesure à cette heure ».
        XCTAssertTrue(DataQualityView.text(gaps[0]).hasPrefix("Depuis le "))
        XCTAssertFalse(DataQualityView.text(gaps[0]).contains("au moins"))
        XCTAssertTrue(DataQualityView.text(gaps[0]).hasSuffix(", aucune mesure à cette heure"))
        // Commencée au bord de la fenêtre et terminée : « Depuis le … au moins, jusqu’au … ».
        XCTAssertTrue(DataQualityView.text(gaps[1]).hasPrefix("Depuis le "))
        XCTAssertTrue(DataQualityView.text(gaps[1]).contains(" au moins, jusqu’au "))
        // Entièrement dans la fenêtre et terminée : « Du … au … ».
        let closed = DataQuality.Gap(start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-3600),
                                     startsBeforeWindow: false, ongoing: false)
        XCTAssertTrue(DataQualityView.text(closed).hasPrefix("Du "))
        XCTAssertTrue(DataQualityView.text(closed).contains(" au "))
        XCTAssertFalse(DataQualityView.text(closed).contains("jusqu’au"))
    }

    func testNoGapWithContinuousReadings() {
        let readings = stride(from: 14 * 86_400.0, through: 0, by: -300).map { reading($0, .libre) }
        XCTAssertTrue(DataQuality.gaps(readings, now: now).isEmpty)
        // Les mesures au doigt ne comblent pas une absence du capteur.
        let fingers = stride(from: 14 * 86_400.0, through: 0, by: -300).map { reading($0, .manual) }
        XCTAssertEqual(DataQuality.gaps(fingers, now: now).count, 1)
    }

    /// Une période de capteur jugé suspect a des mesures : elle est listée à part, pas comme une absence.
    func testSuspectPeriodIsListedApartFromGaps() {
        let readings = stride(from: 14 * 86_400.0, through: 0, by: -300).map { reading($0, .loop) }
        let recent = DateInterval(start: now.addingTimeInterval(-7200), duration: 3600)
        let old = DateInterval(start: now.addingTimeInterval(-20 * 86_400), duration: 3600)
        let straddling = DateInterval(start: now.addingTimeInterval(-15 * 86_400), duration: 2 * 86_400)
        XCTAssertTrue(DataQuality.gaps(readings, now: now).isEmpty)
        XCTAssertEqual(DataQuality.suspect([old, straddling, recent], now: now), [recent, straddling])
        let last = DataQuality.lastSensor([reading(5400, .loop)], now: now, suspect: [recent])
        XCTAssertEqual(last.status, .observed)
        XCTAssertEqual(last.source, "Capteur, lu dans Loop. Mesure d’une période de capteur jugé suspect")
        XCTAssertEqual(DataQuality.lastSensor([reading(600, .libre)], now: now, suspect: [recent]).source,
                       "Capteur, lu par LibreLinkUp")
    }

    /// Chaque heure affichée dit ce qu'elle désigne ; une valeur illisible de la courbe reste indisponible.
    func testDatesSayWhatTheyAre() {
        XCTAssertEqual(DataQuality.lastSensor([reading(60, .loop)], now: now).dateRole, "Mesure du")
        XCTAssertEqual(DataQuality.lastFinger([reading(60, .manual)], now: now).dateRole, "Mesure déclarée du")
        var mgdl = (0..<40).map { Double(100 + $0) }
        mgdl[7] = .nan
        let values = DataQuality.forecast((now.addingTimeInterval(-300), 300, mgdl), now: now)
        XCTAssertNil(values[0].value)
        XCTAssertEqual(values[0].status, .unavailable)
        XCTAssertEqual(values[1].value, 113)
        XCTAssertEqual(values[1].date, now.addingTimeInterval(-300))
        XCTAssertEqual(values[1].dateRole, "Courbe partie de la mesure du")
    }

    /// « 1 ligne » s'accorde au singulier.
    func testOlderLinesAgreeInNumber() {
        XCTAssertEqual(DataQualityView.older(1, one: "ligne plus ancienne n’est pas listée",
                                             many: "lignes plus anciennes ne sont pas listées"),
                       "1 ligne plus ancienne n’est pas listée.")
        XCTAssertEqual(DataQualityView.older(3, one: "ligne plus ancienne n’est pas listée",
                                             many: "lignes plus anciennes ne sont pas listées"),
                       "3 lignes plus anciennes ne sont pas listées.")
    }
}
