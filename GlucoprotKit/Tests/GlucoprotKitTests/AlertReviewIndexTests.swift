import XCTest
@testable import GlucoprotKit

final class AlertReviewIndexTests: XCTestCase {
    func testLinkHiddenWhenNothingToShow() {
        XCTAssertFalse(AlertReviewIndex.isVisible(active: 0, toHandle: 0, unread: 0))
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
                    AlertReviewLink(unread: 1, loop: nil, pending: 1)
                }
                Section("Réglages du menu") {
                    AlertsSettingsLink(loop: nil)
                    AlertMessagesSettingsLink(loop: nil)
                }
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
