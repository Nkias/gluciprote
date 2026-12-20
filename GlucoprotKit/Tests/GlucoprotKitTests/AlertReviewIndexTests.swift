import XCTest
@testable import GlucoprotKit

final class AlertReviewIndexTests: XCTestCase {
    let forecast = ForecastAlert(kind: .hypo, title: "Test", message: "Fictif")
    let duplicate = InboxMessage(kind: .hypo, title: "Test", body: "Fictif", urgent: true, group: "forecast.hypo")
    let other = InboxMessage(kind: .other, title: "Test", body: "Fictif", urgent: true)
    let pump = InboxMessage(kind: .other, title: "Test", body: "Fictif", urgent: true, group: "forecast.pumpFailure")

    func testOnlyActiveForecastIsDeduplicated() {
        XCTAssertEqual(AlertReviewIndex.distinct([other, duplicate, pump], active: [forecast]), [other, pump])
    }

    func testUnreadMessageRemainsWhenForecastEnds() {
        XCTAssertEqual(AlertReviewIndex.distinct([duplicate], active: []), [duplicate])
    }
}

#if targetEnvironment(simulator)
import SwiftUI
import UIKit

extension AlertReviewIndexTests {
    @MainActor
    func testReviewAndMenuLinksRender() async throws {
        let monitor = AlertMonitor()
        let content = NavigationStack {
            List {
                Section("Repas") {
                    AlertReviewLink(messages: [other], loop: nil, pending: 1)
                }
                Section("Réglages du menu") { AlertsSettingsLink(loop: nil) }
            }
        }.environment(monitor).environment(\.locale, Locale(identifier: "fr_FR"))
        let host = UIHostingController(rootView: content)
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 420)
        let window = UIWindow(frame: bounds)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.frame = bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        let image = UIGraphicsImageRenderer(bounds: bounds).image { context in
            host.view.layer.render(in: context.cgContext)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "V100-acces-alertes"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertNotNil(image.cgImage)
    }
}
#endif
