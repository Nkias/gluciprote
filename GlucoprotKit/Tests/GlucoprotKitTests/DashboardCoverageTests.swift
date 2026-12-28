import SwiftUI
import XCTest
@testable import GlucoprotKit

/// V106 lot D : ce que le tableau de bord confie à Loop pour la ligne « couverts, actifs, écart ». Valeurs fictives.
final class DashboardCoverageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_781_092_800)

    private func reading(_ minutesAgo: Double, _ mgdl: Double, _ source: GlucoseReading.Source = .loop) -> GlucoseReading {
        GlucoseReading(date: now.addingTimeInterval(-minutesAgo * 60), mgdl: mgdl, source: source)
    }

    private func point(_ minutes: Double, _ value: Double) -> GlucoseForecast.Point {
        GlucoseForecast.Point(date: now.addingTimeInterval(minutes * 60), value: value)
    }

    func testRequestUsesTheLatestSensorReading() {
        // La saisie au doigt (plus récente) et la mesure datée après « maintenant » ne sont pas la mesure du capteur.
        let readings = [reading(12, 140), reading(3, 155), reading(1, 90, .manual), reading(-4, 300)]
        let request = DashboardCoverageSection.request(readings: readings, points: [], errors: [], settings: Settings(), now: now)
        XCTAssertEqual(request.glucose, 155)
        XCTAssertEqual(request.glucoseDate, now.addingTimeInterval(-180))
    }

    func testRequestWithoutSensorReadingHasNoGlucose() {
        let request = DashboardCoverageSection.request(readings: [reading(2, 120, .manual)], points: [], errors: [],
                                                       settings: Settings(), now: now)
        XCTAssertNil(request.glucose)
        XCTAssertNil(request.glucoseDate)
        XCTAssertTrue(request.forecast.isEmpty)
    }

    func testRequestIsInMgdlWhateverTheDisplayedUnit() {
        var settings = Settings()
        settings.glucoseUnit = .mmol
        settings.rangeLow = 4
        settings.rangeHigh = 10
        // Prévision affichée en mmol/L : 10 mmol/L = 180 mg/dL.
        let request = DashboardCoverageSection.request(readings: [reading(2, 126)], points: [point(60, 10), point(120, 7)],
                                                       errors: [(minutes: 60, error: 18), (minutes: 120, error: 31)],
                                                       settings: settings, now: now)
        XCTAssertEqual(request.forecast.count, 2)
        XCTAssertEqual(request.forecast[0].mgdl, 180, accuracy: 0.001)
        XCTAssertEqual(request.forecast[1].mgdl, 126, accuracy: 0.001)
        XCTAssertEqual(request.forecast[0].date, now.addingTimeInterval(3600))
        XCTAssertEqual(request.rangeLow, 72, accuracy: 0.001)
        XCTAssertEqual(request.rangeHigh, 180, accuracy: 0.001)
        // Les écarts mesurés du journal restent en mg/dL.
        XCTAssertEqual(request.measuredErrors, [60: 18, 120: 31])
        XCTAssertEqual(request.unitLabel, "mmol/L")
        XCTAssertEqual(request.unitDigits, 1)
        XCTAssertEqual(request.unitFactor, 1 / 18.0, accuracy: 0.000001)
    }

    func testRequestInMgdlKeepsTheValues() {
        let request = DashboardCoverageSection.request(readings: [reading(2, 126)], points: [point(60, 151)], errors: [],
                                                       settings: Settings(), now: now)
        XCTAssertEqual(request.forecast.first?.mgdl, 151)
        XCTAssertEqual(request.rangeLow, 70)
        XCTAssertEqual(request.rangeHigh, 180)
        XCTAssertEqual(request.unitLabel, "mg/dL")
        XCTAssertEqual(request.unitDigits, 0)
        XCTAssertEqual(request.measuredErrors, [:])
    }

    /// Sans Loop (Gluciprote seule), il n'y a pas de ligne de couverture : le pont ne répond rien.
    @MainActor func testBridgeWithoutLoopGivesNoCoverage() async {
        let bridge: any GlucoprotLoopBridge = BareBridge()
        let request = DashboardCoverageSection.request(readings: [], points: [], errors: [], settings: Settings(), now: now)
        let info = await bridge.coverageInfo(request)
        XCTAssertNil(info)
    }

    /// Les deux écrans du lot se construisent comme dans la colle de Loop et dans le banc de pile (mêmes appels).
    @MainActor func testScreensAreBuiltAsTheLoopGlueAndTheStackBenchDo() {
        var chosen: [Double] = []
        let quantity = HabitualMealQuantityView(grams: 55, detail: "Moyenne fictive.", maximum: 250) { chosen.append($0) }
        _ = NavigationStack { quantity }
        _ = UIHostingController(rootView: quantity)
        let info = CoverageInfo(line: "Ligne fictive", horizons: ["Dans 2 h : 160"], verdict: "Verdict fictif",
                                suggestion: "Suggestion fictive", notes: ["Note fictive"], offersBolusScreen: true)
        _ = List { CoverageContent(info: info) {} }
        _ = List { CoverageContent(info: nil, read: false) {} }
        XCTAssertEqual(info.horizons.count, 1)
        XCTAssertTrue(chosen.isEmpty, "construire l'écran ne confirme rien")
    }
}
