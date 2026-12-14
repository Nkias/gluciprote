import XCTest
@testable import LoopV4Kit

final class GhostRealDosesTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func at(_ h: Int, _ m: Int, _ s: Int = 0, day: Int = 6) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }

    /// Déjeuner : 14,7 U déclarés à 12:53:49, 14,7 U de la pompe à 12:53:55, le doublon déclaré retiré
    /// des calculs de Loop à 13:08.
    private var lunchEntries: [InsulinLogEntry] {
        [InsulinLogEntry(id: "declare", date: at(12, 53, 49), kind: .bolus, units: 14.7, declared: true,
                         removedFromLoop: at(13, 8)),
         InsulinLogEntry(id: "pompe", date: at(12, 53, 55), kind: .bolus, units: 14.7, declared: false)]
    }

    func testLunchOf0612CountsOnce() {
        let doses = GhostRealDoses.doses(from: lunchEntries)
        XCTAssertEqual(doses.reduce(0) { $0 + $1.units }, 14.7, accuracy: 1e-9)
        XCTAssertEqual(doses.count, 1)
    }

    func testSimulatorTempBasalAndMissingUnitsAreExcluded() {
        let entries = lunchEntries + [
            InsulinLogEntry(id: "sim", date: at(14, 0), kind: .bolus, units: 3, declared: false, simulator: true),
            InsulinLogEntry(id: "basale", date: at(14, 5), kind: .tempBasal, rate: 1, declared: false),
            InsulinLogEntry(id: "vide", date: at(14, 10), kind: .bolus, declared: false)]
        XCTAssertEqual(GhostRealDoses.doses(from: entries).map(\.units), [14.7])
    }

    func testDayReportUsesInsulinLogNotTheDecisionValues() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhostRealDosesTests-\(UUID().uuidString)").appendingPathComponent("j.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let journal = GhostJournal(fileURL: url)
        // Les deux boucles ont noté chacune 14,7 U (avant le retrait du doublon) : 29,4 U au total.
        for (date, units) in [(at(12, 55), 14.7), (at(13, 0), 14.7)] {
            journal.append(GhostDecision(date: date, correctionUnits: 0, mealUnits: 0, locks: [], detectedMeal: nil,
                                         reason: "", realBolusUnits: units, glucose: 150, insulinOnBoard: 0,
                                         needsValidation: false))
        }
        let old = GhostDayReport.build(journal: journal, proposals: [], day: at(12, 0), timeZone: paris)
        XCTAssertEqual(old.realDoses.reduce(0) { $0 + $1.units }, 29.4, accuracy: 1e-9)
        let fixed = GhostDayReport.build(journal: journal, proposals: [], day: at(12, 0), timeZone: paris,
                                         insulinEntries: lunchEntries)
        XCTAssertEqual(fixed.realDoses.reduce(0) { $0 + $1.units }, 14.7, accuracy: 1e-9)
    }

    func testUnreadableOrEmptyLogFallsBackToDecisions() {
        let fallback = [PlannedDose(date: at(12, 55), units: 5)]
        XCTAssertEqual(GhostRealDoses.resolve(entries: nil, fallback: fallback, from: at(0, 0), to: at(23, 0)), fallback)
        XCTAssertEqual(GhostRealDoses.resolve(entries: [], fallback: fallback, from: at(0, 0), to: at(23, 0)), fallback)
    }
}
