import SwiftUI
import UIKit
import XCTest
@testable import GlucoprotKit

/// Point 53 : les pastilles ne sortent jamais de la carte. Le rendu de la capture est écrit seulement si la variable
/// `GLUCIPROT_CAPTURE_DIR` est transmise au test (`TEST_RUNNER_GLUCIPROT_CAPTURE_DIR` avec xcodebuild).
@MainActor
final class MealPillsLayoutTests: XCTestCase {
    private func render<V: View>(_ view: V, width: CGFloat, name: String) -> UIImage? {
        let framed = view.frame(width: width, alignment: .leading).padding(12).background(Theme.background)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        guard let image = renderer.uiImage else { return nil }
        if let dir = ProcessInfo.processInfo.environment["GLUCIPROT_CAPTURE_DIR"], let data = image.pngData() {
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        return image
    }

    func testMealLineWithCancelledDoseFitsInNarrowCard() {
        var meal = Meal(date: .now, items: [], bolus: 0)
        meal.loopDoseCancelled = true
        let width: CGFloat = 320
        let image = render(MealCorrelationLine(meal: meal, readings: [], settings: Settings()).frame(width: width - 24),
                           width: width, name: "l10t1")
        XCTAssertNotNil(image)
        XCTAssertLessThanOrEqual(image?.size.width ?? .infinity, width * 2 + 1)
    }

    func testMacroPillsWithLongNoteStayInWidth() {
        let width: CGFloat = 260
        let image = render(MacroPills(carbs: 1234.5, protein: 98.7, kcal: 4321,
                                      note: "1 portion très généreuse (≈ 350 g, emballage compris)"),
                           width: width, name: "l10t1-macropills")
        XCTAssertNotNil(image)
        XCTAssertLessThanOrEqual(image?.size.width ?? .infinity, width * 2 + 25)
    }
}
