import XCTest
@testable import GlucoprotKit

final class ForecastConeTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let errors: [(minutes: Int, error: Double)] = [(30, 10), (60, 20), (180, 40)]

    private func curve(_ value: Double = 120, minutes: Int = 180) -> [GlucoseForecast.Point] {
        stride(from: 0, through: minutes, by: 5).map {
            GlucoseForecast.Point(date: now.addingTimeInterval(Double($0) * 60), value: value)
        }
    }

    func testErrorInterpolatesBetweenHorizons() {
        XCTAssertEqual(ForecastCone.error(at: 0, errors: errors), 0)
        XCTAssertEqual(ForecastCone.error(at: 15, errors: errors)!, 5, accuracy: 0.001)
        XCTAssertEqual(ForecastCone.error(at: 120, errors: errors)!, 30, accuracy: 0.001)
        XCTAssertEqual(ForecastCone.error(at: 180, errors: errors), 40)
    }

    func testNoExtrapolationBeyondLastHorizon() {
        XCTAssertNil(ForecastCone.error(at: 181, errors: errors))
        XCTAssertNil(ForecastCone.error(at: 10, errors: []))
    }

    func testBandsAreForecastPlusMinusError() throws {
        let bands = try XCTUnwrap(ForecastCone.bands(points: curve(), errors: errors, unit: .mgdl))
        let last = try XCTUnwrap(bands.last)
        XCTAssertEqual(last.low, 80, accuracy: 0.001)
        XCTAssertEqual(last.high, 160, accuracy: 0.001)
        XCTAssertEqual(bands.first?.low, 120)
    }

    func testBandsConvertToDisplayedUnit() throws {
        let bands = try XCTUnwrap(ForecastCone.bands(points: curve(6.0), errors: errors, unit: .mmol))
        XCTAssertEqual(try XCTUnwrap(bands.last).high, 6.0 + 40 / 18.0, accuracy: 0.001)
    }

    func testNoBandsWithoutMeasuredErrors() {
        XCTAssertNil(ForecastCone.bands(points: curve(), errors: [], unit: .mgdl))
    }

    func testBandStopsWhereMeasuresStop() throws {
        let bands = try XCTUnwrap(ForecastCone.bands(points: curve(), errors: [(30, 10), (60, 20)], unit: .mgdl))
        XCTAssertEqual(bands.last?.date, now.addingTimeInterval(3600))
    }

    func testSentenceUsesConeRange() throws {
        let points = curve(142)
        let bands = ForecastCone.bands(points: points, errors: errors, unit: .mgdl)
        XCTAssertEqual(ForecastCone.sentence(points: points, bands: bands, now: now, unit: .mgdl),
                       "Dans 3 h : 142 mg/dL attendus (102 à 182).")
    }

    func testSentenceShowsDashWithoutRange() {
        XCTAssertEqual(ForecastCone.sentence(points: curve(142), bands: nil, now: now, unit: .mgdl),
                       "Dans 3 h : 142 mg/dL attendus (—).")
    }

    func testSentenceNilWhenForecastTooShort() {
        XCTAssertNil(ForecastCone.sentence(points: curve(minutes: 60), bands: nil, now: now, unit: .mgdl))
    }
}
