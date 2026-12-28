import XCTest
@testable import GlucoprotKit

final class FollowUpStatsTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }
    private var now: Date { calendar.date(from: DateComponents(year: 2030, month: 6, day: 20, hour: 15))! }

    /// Une mesure toutes les 5 minutes sur les `days` derniers jours entiers.
    private func series(days: Int, mgdl: Double = 100, step: TimeInterval = 300) -> [GlucoseReading] {
        let interval = FollowUpStats.interval(days: days, now: now, calendar: calendar)
        return stride(from: 0, to: interval.duration, by: step).map {
            GlucoseReading(date: interval.start.addingTimeInterval($0), mgdl: mgdl, source: .libre)
        }
    }

    private func stats(_ days: Int, _ readings: [GlucoseReading]) -> FollowUpStats {
        .make(days: days, now: now, calendar: calendar, readings: readings)
    }

    func testExactDatesExcludeToday() {
        let interval = FollowUpStats.interval(days: 14, now: now, calendar: calendar)
        XCTAssertEqual(interval.start, calendar.date(from: DateComponents(year: 2030, month: 6, day: 6)))
        XCTAssertEqual(interval.end, calendar.date(from: DateComponents(year: 2030, month: 6, day: 20)))
    }

    func testFullPeriod() {
        let value = stats(14, series(days: 14))
        XCTAssertEqual(value.status, .sufficient)
        XCTAssertEqual(value.coverage, 1, accuracy: 0.001)
        XCTAssertEqual(value.daysWithData, 14)
        XCTAssertEqual(value.inRange, 100)
        XCTAssertEqual(value.meanMgdl, 100)
        XCTAssertEqual(value.variation, 0)
        XCTAssertTrue(value.missing.isEmpty)
    }

    func testShortHistoryIsNeverPresentedAsFull() {
        let value = stats(90, series(days: 14))
        XCTAssertEqual(value.status, .partial)
        XCTAssertEqual(value.coverage, 14.0 / 90, accuracy: 0.001)
        XCTAssertEqual(value.daysWithData, 14)
        XCTAssertEqual(value.missing.first?.start, value.interval.start)
    }

    func testNoDataGivesNoFigure() {
        let value = stats(30, [])
        XCTAssertEqual(value.status, .noData)
        XCTAssertNil(value.inRange)
        XCTAssertNil(value.below)
        XCTAssertNil(value.meanMgdl)
        XCTAssertNil(value.variation)
        XCTAssertEqual(value.missing, [value.interval])
    }

    func testManualAndTodayReadingsAreIgnored() {
        let today = GlucoseReading(date: now, mgdl: 300, source: .libre)
        let finger = GlucoseReading(date: now.addingTimeInterval(-86_400), mgdl: 300, source: .manual)
        XCTAssertEqual(stats(14, [today, finger]).status, .noData)
    }

    func testOneMinuteReadingsDoNotInflateCoverage() {
        let value = stats(14, series(days: 7, step: 60))
        XCTAssertEqual(value.coverage, 0.5, accuracy: 0.001)
        XCTAssertEqual(value.status, .partial)
    }

    func testZonesAndVariation() {
        let base = FollowUpStats.interval(days: 14, now: now, calendar: calendar).start
        let readings = [60.0, 100, 140, 200].enumerated().map {
            GlucoseReading(date: base.addingTimeInterval(Double($0.offset) * 300), mgdl: $0.element, source: .loop)
        }
        let value = stats(14, readings)
        XCTAssertEqual(value.below, 25)
        XCTAssertEqual(value.inRange, 50)
        XCTAssertEqual(value.above, 25)
        XCTAssertEqual(value.meanMgdl, 125)
        XCTAssertEqual(value.variation ?? 0, 2675.0.squareRoot() / 125 * 100, accuracy: 0.001)
    }

    func testGapInsideThePeriod() {
        var readings = series(days: 14)
        let hole = readings[1000].date
        readings.removeSubrange(1001..<1013)
        XCTAssertEqual(stats(14, readings).missing, [DateInterval(start: hole, duration: 13 * 300)])
    }

    // MARK: Corrections de la reprise

    /// Un capteur qui mesure toutes les 5 minutes avec 2 secondes de décalage, tantôt avant tantôt après : la période
    /// est couverte en entier. Compter des tranches fixes de 5 minutes en perdait la moitié.
    func testJitteredReadingsStillCoverThePeriod() {
        let interval = FollowUpStats.interval(days: 14, now: now, calendar: calendar)
        let readings = stride(from: 300.0, to: interval.duration, by: 300).enumerated().map { index, offset in
            GlucoseReading(date: interval.start.addingTimeInterval(offset + (index.isMultiple(of: 2) ? -2 : 2)),
                           mgdl: 100, source: .loop)
        }
        let value = stats(14, readings)
        XCTAssertGreaterThan(value.coverage, 0.99)
        XCTAssertEqual(value.status, .sufficient)
    }

    /// Les chiffres sont ceux que l'application calcule déjà (`MedicalExport.zones`, moyenne et écart type du
    /// rapport) sur les mêmes mesures : chaque mesure retenue compte, aucune n'est écartée.
    func testFiguresAreTheIndicatorsAlreadyUsedByTheApp() {
        let interval = FollowUpStats.interval(days: 14, now: now, calendar: calendar)
        // Une mesure par minute : 60 mg/dL à chaque minute multiple de 5, 100 mg/dL sinon.
        let readings = stride(from: 0.0, to: 3 * 86_400, by: 60).enumerated().map { index, offset in
            GlucoseReading(date: interval.start.addingTimeInterval(offset), mgdl: index.isMultiple(of: 5) ? 60 : 100,
                           source: .libre)
        }
        let value = stats(14, readings)
        let zones = MedicalExport.zones(readings.map(\.mgdl))
        XCTAssertEqual(value.below ?? -1, zones[0] + zones[1], accuracy: 0.0001)
        XCTAssertEqual(value.inRange ?? -1, zones[2], accuracy: 0.0001)
        XCTAssertEqual(value.above ?? -1, zones[3] + zones[4], accuracy: 0.0001)
        XCTAssertEqual(value.below ?? -1, 20, accuracy: 0.0001)
        XCTAssertEqual(value.meanMgdl ?? -1, 92, accuracy: 0.0001)
    }

    /// Une période à laquelle il manque dix minutes n'est jamais écrite « 100 % ».
    func testCoveragePercentIsRoundedDown() {
        var readings = series(days: 14)
        XCTAssertEqual(stats(14, readings).coveragePercent, 100)
        readings.removeLast(2)
        let value = stats(14, readings)
        XCTAssertEqual(value.coverage, 4030.0 / 4032, accuracy: 0.00001)
        XCTAssertEqual(value.coveragePercent, 99)
        XCTAssertEqual(value.statusText, "Les mesures couvrent 99 % du temps de la période.")
        XCTAssertEqual(stats(90, series(days: 14)).statusText,
                       "Période partielle : les mesures ne couvrent que 15 % du temps. Les chiffres ne portent que sur les mesures présentes.")
        XCTAssertEqual(stats(30, []).statusText, "Aucune mesure du capteur sur la période.")
    }

    func testProvenanceCountsEachSource() {
        let base = FollowUpStats.interval(days: 14, now: now, calendar: calendar).start
        let readings = [GlucoseReading.Source.loop, .loop, .libre, .manual].enumerated().map {
            GlucoseReading(date: base.addingTimeInterval(Double($0.offset) * 300), mgdl: 100, source: $0.element)
        }
        let value = stats(14, readings)
        XCTAssertEqual(value.readingCount, 3)
        XCTAssertEqual(value.fromLoop, 2)
        XCTAssertEqual(value.fromLibreLinkUp, 1)
        XCTAssertEqual(value.provenanceText, "capteur lu dans Loop (2 mesures), capteur lu par LibreLinkUp (1 mesure)")
        XCTAssertNil(stats(14, []).provenanceText)
        // Séparateur des milliers à la française : « 2 016 » ne se lit pas comme une année. Le caractère d'espace
        // dépend du système, il n'est donc pas comparé tel quel.
        let grouped = FollowUpStats.measures(2016)
        XCTAssertNotEqual(grouped, "2016 mesures")
        XCTAssertEqual(grouped.filter { !$0.isWhitespace }, "2016mesures")
    }

    /// Les mesures d'une période de capteur jugé suspect sont écartées et l'écran le dit.
    func testSuspectPeriodIsExcludedAndSaid() {
        let readings = series(days: 14)
        let suspect = DateInterval(start: readings[100].date, duration: 2 * 3600)
        let value = FollowUpStats.make(days: 14, now: now, calendar: calendar, readings: readings, suspect: [suspect])
        // 25 mesures tombent dans les 2 heures, bornes comprises.
        XCTAssertEqual(value.readingCount, 4032 - 25)
        XCTAssertEqual(value.suspectExcluded, 2 * 3600)
        XCTAssertEqual(value.suspectText, "Capteur jugé suspect : les mesures de 2 h sont écartées de ces chiffres.")
        XCTAssertEqual(value.missing, [DateInterval(start: readings[99].date, end: readings[125].date)])
        XCTAssertLessThan(value.coverage, 1)
        XCTAssertNil(stats(14, readings).suspectText)
    }

    /// Le tableau nomme la période partielle ou vide dans son titre et n'écrit jamais 0 à la place d'une absence.
    func testTableNamesPartialPeriodsAndMissingValues() {
        let periods = [stats(14, series(days: 14, mgdl: 125)), stats(30, series(days: 14, mgdl: 125)), stats(90, [])]
        XCTAssertEqual(periods.map(FollowUpTable.header), ["14 j", "30 j, partielle", "90 j, aucune mesure"])
        let rows = FollowUpTable.rows(periods, unit: .mmol)
        XCTAssertEqual(rows.map(\.title), ["Couverture", "Dans la cible", "Sous la cible", "Au-dessus", "Moyenne (mmol/L)",
                                           "Variabilité (CV)"])
        XCTAssertEqual(rows[0].cells, ["100 %", "46 %", "0 %"])
        XCTAssertEqual(rows[1].cells, ["100 %", "100 %", "indisponible"])
        XCTAssertEqual(rows[2].cells, ["0,0 %", "0,0 %", "indisponible"])
        XCTAssertEqual(rows[4].cells, ["6,9", "6,9", "indisponible"])
        XCTAssertEqual(rows[5].cells, ["0 %", "0 %", "indisponible"])
    }

    /// La cible est dite dans l'unité de l'utilisateur.
    func testTargetIsSaidInTheUserUnit() {
        XCTAssertEqual(FollowUpTable.target(.mgdl), "de 70 à 180 mg/dL")
        XCTAssertEqual(FollowUpTable.target(.gl), "de 0,70 à 1,80 g/L")
        XCTAssertEqual(FollowUpTable.target(.mmol), "de 3,9 à 10,0 mmol/L")
    }
}
