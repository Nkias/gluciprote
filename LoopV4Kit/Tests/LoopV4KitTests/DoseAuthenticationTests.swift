import LocalAuthentication
import XCTest
@testable import LoopV4Kit

final class DoseAuthenticationTests: XCTestCase {
    private struct Fake: DoseAuthenticating {
        var available: Bool, answer: Bool
        func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool { available }
        func evaluatePolicy(_ policy: LAPolicy, localizedReason: String, reply: @escaping @Sendable (Bool, Error?) -> Void) {
            reply(answer, answer ? nil : LAError(.userCancel))
        }
    }
    private func outcome(available: Bool, answer: Bool) -> DoseAuthentication.Outcome? {
        let done = expectation(description: "réponse")
        nonisolated(unsafe) var result: DoseAuthentication.Outcome?
        DoseAuthentication.request("essai", context: Fake(available: available, answer: answer)) { result = $0; done.fulfill() }
        wait(for: [done], timeout: 2)
        return result
    }
    /// Défaut hérité de Loop : identification indisponible = dose envoyée.
    func testUnavailableNeverConfirms() { XCTAssertEqual(outcome(available: false, answer: true), .unavailable) }
    func testRefusedNeverConfirms() { XCTAssertEqual(outcome(available: true, answer: false), .refused) }
    func testConfirmed() { XCTAssertEqual(outcome(available: true, answer: true), .confirmed) }
}
