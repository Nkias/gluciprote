import XCTest
@testable import LoopV4Kit

/// Contrôle de la décision initiale hors repas, sans connecteur ni requête de pompe.
final class OffMealSafetyReplayTests: XCTestCase {
    let paris = TimeZone(identifier: "Europe/Paris")!
    private func time(_ hour: Int, _ minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: hour, minute: minute))!
    }

    func testOffMealNoAutomaticSendBelow100AcrossModesAndMidnight() {
        var checked = 0
        for now in [time(0,0), time(5,59), time(6,0), time(12,0), time(23,18), time(23,55)] {
            for mode in LoopMode.allCases {
                for glucose in [69.0, 89.0, 90.0, 99.0, 99.9] {
                    for iob in [-0.5, 0.0, 1.0] {
                        let outcome = ClosedCorrectionPolicy.decide(mode: mode, glucose: glucose, predicted30: 250,
                            correction: 1, inMealWindow: false, sensitivity: 40, insulinOnBoard: iob,
                            lastInjected: nil, now: now, timeZone: paris)
                        if case .send = outcome { XCTFail("Envoi automatique inattendu à la décision initiale") }
                        checked += 1
                    }
                }
            }
        }
        XCTAssertEqual(checked, 270)
    }

    func testOffMealUnknownReadingDoesNotAuthorizeAutomaticSend() {
        for reading in [nil, Double.nan, Double.infinity] as [Double?] {
            let outcome = ClosedCorrectionPolicy.decide(mode: .closed, glucose: reading, predicted30: 250,
                correction: 1, inMealWindow: false, sensitivity: 40, insulinOnBoard: 0,
                lastInjected: nil, now: time(12,0), timeZone: paris)
            if case .send = outcome { XCTFail("Mesure manquante ou non finie") }
        }
    }
}

extension OffMealSafetyReplayTests {
    /// Diagnostic isolé, sans exécuter la commande. Ce résultat décrit une limite, pas une garantie.
    func testFreshLowerReadingNeedsIndependentReevaluation() throws {
        let now = time(12, 0)
        func initial(_ reading: Double) -> Bool {
            let result = ClosedCorrectionPolicy.decide(mode: .closed, glucose: reading, predicted30: 250,
                correction: 1, inMealWindow: false, sensitivity: 40, insulinOnBoard: 0,
                lastInjected: nil, now: now, timeZone: paris)
            if case .send = result { return true }
            return false
        }
        let reservation = AutoSendReservation()
        let token = try XCTUnwrap(reservation.acquire(uptime: 100))
        defer { reservation.release(token) }
        XCTAssertTrue(initial(210))
        XCTAssertFalse(initial(99))
        // Le contrat de lastMoment reçoit seulement l’âge de la nouvelle mesure.
        let refusal = AutoSendRecheck.lastMoment(reservation: reservation, token: token,
            mode: .closed, isCorrection: true, pumpPiloted: true, glucoseAge: 1,
            now: now.addingTimeInterval(2), timeZone: paris, uptime: 102)
        XCTAssertNil(refusal, "Revoir ce test de caractérisation si le contrôle final est renforcé")
    }
}

extension OffMealSafetyReplayTests {
    /// Simulation uniquement. Toute nouvelle mesure invalide la décision précédente,
    /// même si la valeur est identique. Un compteur tient lieu de destinataire.
    func testOffMealInvalidationAtBothWaits() throws {
        let start = time(12, 0)
        for stage in [0, 1, 2] {
            for replacement in [99.0, nil, .nan, 210.0] as [Double?] {
                let reservation = AutoSendReservation()
                let token = try XCTUnwrap(reservation.acquire(uptime: 100))
                defer { reservation.release(token) }
                var sample: (revision: Int, value: Double?) = (1, 210)
                let initial = sample
                let result = ClosedCorrectionPolicy.decide(mode: .closed, glucose: initial.value,
                    predicted30: 250, correction: 1, inMealWindow: false, sensitivity: 40,
                    insulinOnBoard: 0, lastInjected: nil, now: start, timeZone: paris)
                guard case .send = result else { return XCTFail("Décision fictive initiale absente") }
                if stage == 1 { sample = (2, replacement) }
                let refusal = AutoSendRecheck.lastMoment(reservation: reservation, token: token,
                    mode: .closed, isCorrection: true, pumpPiloted: true,
                    glucoseAge: sample.value == nil ? nil : 1, now: start.addingTimeInterval(2),
                    timeZone: paris, uptime: 102)
                // Seconde attente simulée, après lastMoment et avant le destinataire fictif.
                if stage == 2 { sample = (2, replacement) }
                var calls = 0
                if refusal == nil, sample.revision == initial.revision { calls += 1 }
                XCTAssertEqual(calls, stage == 0 ? 1 : 0, "Étape \(stage)")
            }
        }
    }
}
