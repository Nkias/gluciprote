import XCTest
@testable import GlucoprotKit

final class GlucoseBandTests: XCTestCase {
    private func band(_ v: Double?) -> DashboardNowSection.GlucoseBand? {
        DashboardNowSection.glucoseBand(value: v, low: 70, high: 180)
    }

    func test_belowTargetIsLow() { XCTAssertEqual(band(55), .low) }
    func test_inTargetIsInRange() { XCTAssertEqual(band(120), .inRange) }
    func test_aboveTargetIsHigh() { XCTAssertEqual(band(250), .high) }
    func test_boundsAreInRange() {
        XCTAssertEqual(band(70), .inRange)
        XCTAssertEqual(band(180), .inRange)
        XCTAssertEqual(band(69.9), .low)
        XCTAssertEqual(band(180.1), .high)
    }
    func test_unknownIsNil() { XCTAssertNil(band(nil)) }
}
