import XCTest
@testable import LoopV4Kit

/// (V104, décisions de conception) Duo, carré ou repas en deux parts, prévision sous 70 mg/dL : l'utilisateur valide avec
/// Face ID ou le code, sinon tout est annulé.
final class SplitValidationTests: XCTestCase {
    private var dir: URL!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let utc = TimeZone(identifier: "UTC")!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("split-validation-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private final class Box { var sent: [Double] = []; var alerts: [String] = []; var pending: ((SplitSendResult) -> Void)? }

    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    private func runner() -> SplitBolusRunner {
        let r = SplitBolusRunner(directory: dir)
        r.limits = { (0.05, 25) }
        return r
    }

    @discardableResult
    private func start(_ r: SplitBolusRunner, _ kind: SplitBolusKind = .duo, units: Double = 6, minutes: Int? = nil,
                       forecastAfter: Date? = nil) -> SplitBolusRecord? {
        r.start(kind: kind, totalUnits: units, durationMinutes: minutes, now: t0, forecastAfter: forecastAfter, asksValidation: true)
    }

    private func tick(_ r: SplitBolusRunner, _ box: Box, _ minutes: Double, forecast: Double?, reachable: Bool = true,
                      forecastDate: Date? = nil, glucoseDate: Date? = nil, answer: SplitSendResult? = .delivered) {
        let now = at(minutes), glucoseDate = glucoseDate ?? now
        r.observe(forecastMinMgdl: forecast, glucoseDate: glucoseDate, forecastDate: forecastDate ?? now)
        var env = SplitBolusEnvironment(
            minForecastMgdl: { forecast }, glucoseDate: { glucoseDate }, pumpReachable: { reachable },
            send: { units, _, done in box.sent.append(units); if let answer { done(answer) } else { box.pending = done } },
            log: { text, alert in if alert { box.alerts.append(text) } })
        env.forecastDate = { forecastDate ?? now }
        r.tick(now: now, environment: env)
    }

    func testLowForecastAsksOnceInsteadOfCancelling() throws {
        let r = runner(), b = Box()
        let asked = expectation(description: "une seule demande")
        asked.assertForOverFulfill = true
        r.onValidationAsked = { isNew in XCTAssertTrue(isNew); asked.fulfill() }
        start(r)
        tick(r, b, 1, forecast: 62)
        let request = try XCTUnwrap(r.pendingValidation(now: at(1)))
        XCTAssertEqual([request.forecast, request.nextUnits, request.remaining, request.sent], [62, 3, 6, 0])
        XCTAssertEqual(request.deadline, at(31))
        // Rien ne part sans réponse, même si la prévision remonte ou baisse encore.
        tick(r, b, 2, forecast: 50)
        tick(r, b, 3, forecast: 140)
        XCTAssertEqual(b.sent, [])
        XCTAssertEqual(b.alerts, [])
        XCTAssertEqual(r.committedUnits, 6, accuracy: 1e-9)
        XCTAssertEqual(r.pendingValidation(now: at(3))?.isSameRequest(as: request), true)
        wait(for: [asked], timeout: 2)
    }

    /// Accord donné : l'envoi part une fois, les suivants aussi tant que la prévision ne descend pas de plus de 5 mg/dL.
    func testAcceptedPlanSendsThenKeepsGoingWithinMargin() throws {
        let r = runner(), b = Box()
        start(r)
        tick(r, b, 1, forecast: 62)
        let request = try XCTUnwrap(r.pendingValidation(now: at(1)))
        XCTAssertTrue(r.acceptValidation(request, now: at(2)))
        XCTAssertFalse(r.acceptValidation(request, now: at(2)), "une réponse, un seul effet")
        XCTAssertFalse(r.refuseValidation(request, why: "vieille fenêtre", now: at(2)), "n'annule pas un plan déjà validé")
        tick(r, b, 2, forecast: 61)
        tick(r, b, 2.5, forecast: 61)
        XCTAssertEqual(b.sent, [3])
        tick(r, b, 31, forecast: 57)
        XCTAssertEqual(b.sent, [3, 3])
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(b.alerts, [])
    }

    func testForecastBelowTheAcceptedOneAsksAgain() throws {
        let r = runner(), b = Box()
        start(r)
        tick(r, b, 1, forecast: 62)
        XCTAssertTrue(r.acceptValidation(try XCTUnwrap(r.pendingValidation(now: at(1))), now: at(1)))
        tick(r, b, 1, forecast: 62)
        tick(r, b, 31, forecast: 56.9)
        XCTAssertEqual(b.sent, [3])
        let again = try XCTUnwrap(r.pendingValidation(now: at(31)))
        XCTAssertEqual([again.forecast, again.nextUnits, again.remaining, again.sent], [56.9, 3, 3, 3])
        XCTAssertTrue(r.acceptValidation(again, now: at(32)))
        tick(r, b, 32, forecast: 55)
        XCTAssertEqual(b.sent, [3, 3])
    }

    func testRefusalCancelsAndSaysWhy() throws {
        let r = runner(), b = Box()
        start(r)
        tick(r, b, 1, forecast: 62)
        let request = try XCTUnwrap(r.pendingValidation(now: at(1)))
        XCTAssertTrue(r.refuseValidation(request, why: "identification refusée ou annulée", now: at(2)))
        XCTAssertFalse(r.isActive)
        XCTAssertNil(r.pendingValidation(now: at(2)))
        XCTAssertFalse(r.acceptValidation(request, now: at(2)))
        XCTAssertEqual(r.committedUnits, 0)
        let note = try XCTUnwrap(r.record?.note)
        XCTAssertTrue(note.hasPrefix("Aucune insuline envoyée, 6 U annulées : identification refusée ou annulée."), note)
        tick(r, b, 3, forecast: 140)
        XCTAssertEqual(b.sent, [])
    }

    func testWithoutAnswerEverythingIsCancelledAfterThirtyMinutes() throws {
        let r = runner(), b = Box()
        start(r)
        tick(r, b, 1, forecast: 62)
        tick(r, b, 30.9, forecast: 62)
        XCTAssertTrue(r.isActive)
        let last = try XCTUnwrap(r.pendingValidation(now: at(30.9)))
        XCTAssertNil(r.pendingValidation(now: at(31)), "délai passé : la fenêtre se ferme avant même le passage qui annule")
        XCTAssertFalse(r.acceptValidation(last, now: at(31)))
        tick(r, b, 31, forecast: 140)
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(b.sent, [])
        XCTAssertEqual(b.alerts.count, 1)
        XCTAssertTrue(b.alerts[0].contains("pas de réponse à la demande de validation"), b.alerts[0])
    }

    /// Demande sur le dernier envoi : elle expire à la borne de rattrapage du plan (30 min après la date prévue), pas après.
    func testRequestNeverOutlivesTheCatchUpBound() throws {
        let r = runner(), b = Box()
        start(r)
        tick(r, b, 0, forecast: 120)
        tick(r, b, 30, forecast: 120, reachable: false)
        tick(r, b, 45, forecast: 62)
        XCTAssertEqual(try XCTUnwrap(r.pendingValidation(now: at(45))).deadline, at(60))
        tick(r, b, 60, forecast: 62)
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(b.sent, [3])
        XCTAssertTrue(b.alerts[0].hasPrefix("3 U envoyées, 3 U annulées"), b.alerts[0])
    }

    /// Réponse tardive sur un carré : les envois en retard partent ensemble. La fenêtre dit la vraie dose, et un accord donné pour
    /// 0,5 U n'en fait jamais partir 2.
    func testLateAnswerIsBoundToTheDoseThatReallyLeaves() throws {
        let r = runner(), b = Box()
        start(r, .square, minutes: 84)
        tick(r, b, 0, forecast: 62)
        let first = try XCTUnwrap(r.pendingValidation(now: at(0)))
        XCTAssertEqual([first.nextUnits, first.remaining], [0.5, 6])
        XCTAssertFalse(first.includesLate)
        let late = try XCTUnwrap(r.pendingValidation(now: at(25)))
        XCTAssertEqual(late.nextUnits, 2, accuracy: 1e-9)
        XCTAssertTrue(late.includesLate)
        XCTAssertTrue(late.isSameRequest(as: first))
        XCTAssertFalse(first.covers(late))
        XCTAssertFalse(r.acceptValidation(first, now: at(25)))
        tick(r, b, 25, forecast: 62)
        XCTAssertEqual(b.sent, [])
        XCTAssertTrue(r.acceptValidation(late, now: at(25)))
        tick(r, b, 25, forecast: 62)
        XCTAssertEqual(b.sent.count, 1)
        XCTAssertEqual(b.sent[0], 2, accuracy: 1e-9)
        XCTAssertEqual(r.committedUnits, 4, accuracy: 1e-9)
    }

    /// La dose annoncée est celle du moteur, à tout moment de l'attente, duo comme carré.
    func testAnnouncedDoseAlwaysMatchesTheEngine() throws {
        for (kind, minutes) in [(SplitBolusKind.duo, nil), (.square, 45), (.square, 120), (.square, 180)] as [(SplitBolusKind, Int?)] {
            for wait in stride(from: 0.0, to: 30, by: 1) {
                let r = runner(), b = Box()
                start(r, kind, units: 7.35, minutes: minutes)
                tick(r, b, 0, forecast: 62)
                let request = try XCTUnwrap(r.pendingValidation(now: at(wait)))
                XCTAssertTrue(r.acceptValidation(request, now: at(wait)))
                tick(r, b, wait, forecast: 62)
                XCTAssertEqual(b.sent.count, 1, "\(kind) \(wait) min")
                XCTAssertEqual(b.sent.first ?? 0, request.nextUnits, accuracy: 1e-9, "\(kind) \(wait) min")
                r.cancel(now: at(wait))
            }
        }
    }

    /// Prévision tombée sous 70 entre la décision et l'appel à la pompe : l'envoi est retiré, la question est posée, rien n'est perdu
    /// ni envoyé deux fois.
    func testDropAtLastMomentAsksAndNothingLeavesTwice() throws {
        let r = runner(), b = Box()
        let asked = expectation(description: "demande annoncée")
        r.onValidationAsked = { _ in asked.fulfill() }
        start(r)
        tick(r, b, 1, forecast: 90, answer: nil)
        let id = try XCTUnwrap(r.record?.inFlightSendID)
        r.observe(forecastMinMgdl: 62, glucoseDate: at(1))
        XCTAssertNotNil(r.lastMomentRefusal(sendID: id, now: at(1)))
        XCTAssertFalse(r.markCallStarted(sendID: id), "l'envoi retiré ne peut plus partir")
        b.pending?(.notSent)
        wait(for: [asked], timeout: 2)
        XCTAssertEqual(r.committedUnits, 6, accuracy: 1e-9)
        let request = try XCTUnwrap(r.pendingValidation(now: at(1)))
        XCTAssertTrue(r.acceptValidation(request, now: at(2)))
        tick(r, b, 2, forecast: 62, answer: nil)
        let second = try XCTUnwrap(r.record?.inFlightSendID)
        XCTAssertNotEqual(id, second)
        XCTAssertNil(r.lastMomentRefusal(sendID: second, now: at(2)), "validé : le dernier contrôle laisse partir")
        XCTAssertTrue(r.markCallStarted(sendID: second))
        b.pending?(.delivered)
        XCTAssertEqual(r.record?.plan.sentUnits, 3)
    }

    func testRelaunchAndCancellationsDropTheRequest() throws {
        let r = runner(), b = Box()
        start(r)
        tick(r, b, 1, forecast: 62)
        let request = try XCTUnwrap(r.pendingValidation(now: at(1)))
        let relaunched = runner()
        XCTAssertFalse(relaunched.isActive)
        XCTAssertFalse(relaunched.acceptValidation(request, now: at(2)))
        XCTAssertNil(relaunched.record?.validationAskedAt)
        XCTAssertTrue(try XCTUnwrap(relaunched.takeInterruptionNotice()).contains("6,00 U non envoyés"))
        r.cancelEverything(now: at(2))
        XCTAssertNil(r.pendingValidation(now: at(2)))
        XCTAssertFalse(r.acceptValidation(request, now: at(2)))
        // Un autre plan ne se laisse pas valider par l'ancienne fenêtre.
        start(r)
        tick(r, b, 3, forecast: 62)
        XCTAssertFalse(r.acceptValidation(request, now: at(3)))
        XCTAssertFalse(r.refuseValidation(request, why: "", now: at(3)))
        XCTAssertTrue(r.isActive)
        XCTAssertEqual(b.sent, [])
    }

    /// « Pas encore parti » se tait pendant la demande, et reste surveillé après l'accord.
    func testLateNoticeWaitsForTheAnswer() throws {
        let r = runner(), b = Box()
        let id = try XCTUnwrap(start(r)).id
        tick(r, b, 1, forecast: 62)
        XCTAssertNil(r.takeFirstSendLate(planID: id, now: at(5)))
        XCTAssertTrue(r.acceptValidation(try XCTUnwrap(r.pendingValidation(now: at(5))), now: at(5)))
        tick(r, b, 5, forecast: 62, reachable: false)
        XCTAssertTrue(try XCTUnwrap(r.takeFirstSendLate(planID: id, now: at(7.1))).contains("pompe injoignable"))
    }

    /// La question n'est posée que si l'envoi pourrait partir tout de suite, sur une prévision à jour qui contient le repas.
    func testNeverAsksOnAnOldForecastOrWithoutPump() {
        let r = runner(), b = Box()
        start(r, forecastAfter: t0)
        tick(r, b, 1, forecast: 62, forecastDate: at(-1))
        XCTAssertNil(r.pendingValidation(now: at(1)), "prévision d'avant le repas")
        tick(r, b, 2, forecast: 62, reachable: false)
        XCTAssertNil(r.pendingValidation(now: at(2)), "pompe injoignable")
        tick(r, b, 31, forecast: 62, forecastDate: at(20))
        XCTAssertNil(r.pendingValidation(now: at(31)), "prévision de plus de 5 min")
        tick(r, b, 32, forecast: 62)
        XCTAssertNotNil(r.pendingValidation(now: at(32)))
        XCTAssertEqual(b.sent, [])
    }

    /// Prévision ou glycémie inconnue : annulé comme avant, jamais proposé à la validation.
    func testUnknownForecastStillCancels() {
        let r = runner(), b = Box()
        start(r)
        tick(r, b, 1, forecast: nil)
        XCTAssertFalse(r.isActive)
        XCTAssertNil(r.pendingValidation(now: at(1)))
        XCTAssertEqual(b.alerts.count, 1)
    }

    /// Écran Bolus : une prévision basse calculée avant le lancement ne contient ni ce bolus ni les glucides à peine enregistrés.
    /// Loop recalcule d'abord ; rien ne part ni n'est demandé d'ici là.
    func testForecastFromBeforeTheLaunchIsRecalculatedFirst() throws {
        for (next, asks) in [(62.0, true), (120.0, false)] {
            let r = runner(), b = Box()
            let recalculated = expectation(description: "nouveau calcul demandé")
            r.requestForecast = { recalculated.fulfill() }
            r.onValidationAsked = { _ in XCTAssertTrue(asks) }
            start(r)
            tick(r, b, 0.1, forecast: 62, forecastDate: at(-2), glucoseDate: at(-2))
            wait(for: [recalculated], timeout: 2)
            XCTAssertNil(r.pendingValidation(now: at(0.1)))
            XCTAssertEqual(b.sent, [])
            XCTAssertEqual(r.committedUnits, 6, accuracy: 1e-9)
            r.requestForecast = nil
            tick(r, b, 1, forecast: next)
            XCTAssertEqual(r.pendingValidation(now: at(1)) != nil, asks)
            XCTAssertEqual(b.sent, asks ? [] : [3])
            r.cancel(now: at(1))
        }
    }

    /// Même règle au dernier contrôle, juste avant la pompe.
    func testLastMomentForecastFromBeforeTheLaunchNeitherSendsNorAsks() throws {
        let r = runner(), b = Box()
        start(r)
        tick(r, b, 1, forecast: 90, answer: nil)
        let id = try XCTUnwrap(r.record?.inFlightSendID)
        r.observe(forecastMinMgdl: 62, glucoseDate: at(-1), forecastDate: at(-1))
        XCTAssertNotNil(r.lastMomentRefusal(sendID: id, now: at(1)))
        XCTAssertFalse(r.markCallStarted(sendID: id))
        b.pending?(.notSent)
        XCTAssertNil(r.pendingValidation(now: at(1)))
        XCTAssertEqual(r.committedUnits, 6, accuracy: 1e-9)
        tick(r, b, 2, forecast: 62)
        XCTAssertNotNil(r.pendingValidation(now: at(2)))
    }

    // MARK: Écran Bolus d'un repas : glucides enregistrés juste après le lancement

    @discardableResult
    private func startMealScreen(_ r: SplitBolusRunner) -> SplitBolusRecord? {
        r.start(kind: .duo, totalUnits: 6, durationMinutes: nil, now: t0, asksValidation: true, mealExpected: true)
    }

    /// Prévision basse sans le repas : la question attend ses glucides, et l'attente ne relance pas Loop en boucle. Avec eux, la dose
    /// part sans question ; à 70 ou plus sans eux, elle part tout de suite comme avant.
    func testMealScreenWaitsForItsCarbsBeforeAsking() throws {
        let r = runner(), b = Box()
        r.onValidationAsked = { _ in XCTFail("aucune question sur une prévision sans le repas") }
        let looping = expectation(description: "aucun calcul demandé pendant l'attente")
        looping.isInverted = true
        r.requestForecast = { looping.fulfill() }
        startMealScreen(r)
        tick(r, b, 0.1, forecast: 45)
        XCTAssertEqual(r.record?.note, SplitValidation.mealExpectedText)
        wait(for: [looping], timeout: 0.3)
        let recalculated = expectation(description: "calcul demandé avec les glucides")
        r.requestForecast = { recalculated.fulfill() }
        r.mealRecorded(now: at(1))
        wait(for: [recalculated], timeout: 2)
        r.requestForecast = nil
        tick(r, b, 1.5, forecast: 45, forecastDate: at(0.9), glucoseDate: at(0.9))
        XCTAssertNil(r.pendingValidation(now: at(1.5)), "prévision d'avant les glucides")
        XCTAssertEqual(b.sent, [])
        XCTAssertEqual(r.committedUnits, 6, accuracy: 1e-9)
        tick(r, b, 2, forecast: 130)
        XCTAssertEqual(b.sent, [3])
        XCTAssertEqual(b.alerts, [])
        r.cancel(now: at(2))
        startMealScreen(r)
        tick(r, b, 0, forecast: 70)
        XCTAssertEqual(b.sent, [3, 3])
    }

    /// Glucides jamais enregistrés : la question est posée sans eux après 3 min, et le dit. Le plan n'est pas bloqué.
    func testMealScreenAsksWithoutCarbsAfterThreeMinutes() throws {
        let r = runner(), b = Box()
        startMealScreen(r)
        tick(r, b, 2.9, forecast: 45)
        XCTAssertNil(r.pendingValidation(now: at(2.9)))
        tick(r, b, 3, forecast: 45)
        let asked = try XCTUnwrap(r.pendingValidation(now: at(3)))
        XCTAssertFalse(asked.includesMeal)
        XCTAssertTrue(asked.message(timeZone: utc).contains("Seuls les glucides déjà enregistrés sont comptés."))
        XCTAssertEqual(b.sent, [])
    }

    /// Accord donné sans les glucides, puis glucides enregistrés : il vaut pour la première prévision qui les contient, moins 5 mg/dL.
    /// Une prévision bien plus basse ensuite repose la question.
    func testAgreementGivenWithoutTheMealIsBroughtUpToIt() throws {
        for (withMeal, later, asks) in [(62.0, 58.0, false), (62, 35, true), (130, 90, false), (130, 60, true)] {
            let r = runner(), b = Box()
            start(r)
            tick(r, b, 1, forecast: 20)
            XCTAssertTrue(r.acceptValidation(try XCTUnwrap(r.pendingValidation(now: at(1))), now: at(1)))
            tick(r, b, 1, forecast: 20)
            XCTAssertEqual(b.sent, [3])
            r.mealRecorded(now: at(2))
            tick(r, b, 3, forecast: withMeal)
            XCTAssertNil(r.pendingValidation(now: at(3)))
            tick(r, b, 31, forecast: later)
            XCTAssertEqual(r.pendingValidation(now: at(31))?.includesMeal, asks ? true : nil, "\(withMeal) puis \(later)")
            XCTAssertEqual(b.sent, asks ? [3] : [3, 3], "\(withMeal) puis \(later)")
            r.cancel(now: at(31))
        }
    }

    /// Demande affichée quand les glucides arrivent : retirée, puis rejugée avec eux. Un ancien « Envoyer » n'envoie rien, un ancien
    /// « Annuler » arrête quand même ce bolus.
    func testRequestIsWithdrawnWhenTheMealIsRecorded() throws {
        for cancels in [false, true] {
            let r = runner(), b = Box()
            start(r)
            tick(r, b, 1, forecast: 45)
            let old = try XCTUnwrap(r.pendingValidation(now: at(1)))
            r.mealRecorded(now: at(2))
            XCTAssertNil(r.pendingValidation(now: at(2)))
            XCTAssertFalse(r.acceptValidation(old, now: at(2)))
            if cancels {
                XCTAssertTrue(r.refuseValidation(old, why: "annulé à ta demande", now: at(2)))
                XCTAssertFalse(r.isActive)
            }
            tick(r, b, 4, forecast: 62)
            XCTAssertEqual(r.pendingValidation(now: at(4))?.includesMeal, cancels ? nil : true)
            XCTAssertEqual(b.sent, [])
            r.cancel(now: at(4))
        }
    }

    /// Accord donné plus tôt, prévision plus basse, puis glucides enregistrés pendant Face ID : « Annuler » arrête quand même le reste.
    func testCancelWorksAfterAnOlderAgreement() throws {
        let r = runner(), b = Box()
        start(r)
        tick(r, b, 1, forecast: 62)
        let first = try XCTUnwrap(r.pendingValidation(now: at(1)))
        XCTAssertTrue(r.acceptValidation(first, now: at(1)))
        tick(r, b, 1, forecast: 62)
        XCTAssertEqual(b.sent, [3])
        XCTAssertFalse(r.refuseValidation(first, why: "vieille fenêtre", now: at(2)))
        tick(r, b, 31, forecast: 50)
        let second = try XCTUnwrap(r.pendingValidation(now: at(31)))
        r.mealRecorded(now: at(32))
        XCTAssertNil(r.pendingValidation(now: at(32)))
        XCTAssertTrue(r.refuseValidation(second, why: "annulé à ta demande", now: at(32)))
        XCTAssertFalse(r.isActive)
        tick(r, b, 33, forecast: 130)
        XCTAssertEqual(b.sent, [3])
    }

    /// Bolus en échec refait en duo ou carré : lancement et envois, incertains compris, comptent autour de l'heure de l'échec.
    func testPlanCountsAroundAFailure() throws {
        let r = runner(), b = Box()
        start(r)
        let started = try XCTUnwrap(r.record)
        XCTAssertTrue(started.acted(near: at(-4), within: 600))
        XCTAssertFalse(started.acted(near: at(-11), within: 600))
        tick(r, b, 1, forecast: 130)
        tick(r, b, 31, forecast: 130)
        XCTAssertEqual(b.sent, [3, 3])
        let done = try XCTUnwrap(r.record)
        XCTAssertTrue(done.acted(near: Date(), within: 600), "l'heure d'un envoi est celle de la réponse de la pompe")
        XCTAssertFalse(done.acted(near: at(15), within: 600))
    }

    /// Le journal ne dit « peut-être injectée » que pour un envoi sans confirmation de la pompe.
    func testOnlyAnUnconfirmedSendIsUncertain() throws {
        let r = runner(), b = Box()
        start(r)
        tick(r, b, 1, forecast: 120, answer: .uncertain)
        start(r)
        tick(r, b, 1, forecast: 120, answer: nil)
        XCTAssertNil(r.lastMomentRefusal(sendID: try XCTUnwrap(r.record?.inFlightSendID), now: at(1)))
        tick(r, b, 7, forecast: 120)
        XCTAssertEqual(b.alerts.map(SplitBolusRunner.saysUncertain), [true, true], "\(b.alerts)")
        b.alerts = []
        start(r)
        tick(r, b, 1, forecast: nil)
        start(r)
        tick(r, b, 1, forecast: 62)
        tick(r, b, 31, forecast: 62)
        XCTAssertEqual(b.alerts.map(SplitBolusRunner.saysUncertain), [false, false], "\(b.alerts)")
    }

    /// « Reste dans 25 min » d'un repas en deux parts : la question est posée ; validé, le reste part une fois, refusé, il est annulé.
    func testSafePartRestAsksBelowSeventy() throws {
        for accepts in [true, false] {
            let r = runner(), b = Box()
            r.startSafePart(2, rest: 4, now: t0)
            tick(r, b, 0, forecast: 120)
            tick(r, b, 25, forecast: 62)
            XCTAssertEqual(b.sent, [2])
            let request = try XCTUnwrap(r.pendingValidation(now: at(25)))
            XCTAssertEqual([request.nextUnits, request.remaining, request.sent], [4, 4, 2])
            XCTAssertEqual(request.deadline, at(55))
            XCTAssertTrue(request.includesMeal)
            if accepts {
                XCTAssertTrue(r.acceptValidation(request, now: at(26)))
                tick(r, b, 26, forecast: 62)
                tick(r, b, 27, forecast: 62)
            } else {
                XCTAssertTrue(r.refuseValidation(request, why: "annulé à ta demande", now: at(26)))
                tick(r, b, 27, forecast: 140)
            }
            XCTAssertEqual(b.sent, accepts ? [2, 4] : [2])
            XCTAssertFalse(r.isActive)
        }
    }

    /// Première part demandée : passé 25 min elle serait en retard et tout serait annulé. La demande s'arrête donc avant, sans jamais
    /// proposer les deux parts ensemble.
    func testSafePartFirstRequestEndsBeforeTheSecondPart() throws {
        let r = runner(), b = Box()
        r.startSafePart(2, rest: 4, now: t0)
        tick(r, b, 1, forecast: 62)
        for minutes in [1.0, 24.9] {
            let request = try XCTUnwrap(r.pendingValidation(now: at(minutes)))
            XCTAssertEqual([request.nextUnits, request.remaining], [2, 6])
            XCTAssertEqual(request.deadline, at(25))
        }
        let last = try XCTUnwrap(r.pendingValidation(now: at(24.9)))
        XCTAssertFalse(r.acceptValidation(last, now: at(25)))
        tick(r, b, 25, forecast: 140)
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(b.sent, [])
        XCTAssertEqual(r.record?.safePartProgress, .nothingSent)
        XCTAssertTrue(try XCTUnwrap(b.alerts.first).contains("pas de réponse"))
    }

    /// Plan sans ce champ, comme dans un fichier de la V103 : le reste est annulé sans question.
    func testPlansWithoutTheFlagStillCancelBelowSeventy() throws {
        let r = runner(), b = Box()
        r.start(kind: .duo, totalUnits: 4, durationMinutes: nil, now: t0)
        r.mealRecorded(now: t0)
        let json = try String(contentsOf: dir.appendingPathComponent("split-bolus.json"), encoding: .utf8)
        for key in ["asksValidation", "includesMeal", "validationAskedAt", "validationForecast", "acceptedForecast", "mealExpectedUntil",
                    "mealRecordedAt"] {
            XCTAssertFalse(json.contains(key), "champ absent : fichier identique à celui de la V103")
        }
        tick(r, b, 1, forecast: 69.9)
        XCTAssertFalse(r.isActive)
        XCTAssertNil(r.pendingValidation(now: at(1)))
        XCTAssertEqual(b.sent, [])
        XCTAssertEqual(b.alerts.count, 1)
    }

    /// Écran Bolus : aucun texte ne parle d'un repas ni de glucides enregistrés, l'app n'en sait rien.
    func testTextsWithoutMeal() throws {
        let r = runner(), b = Box()
        start(r)
        tick(r, b, 1, forecast: 62)
        let request = try XCTUnwrap(r.pendingValidation(now: at(1)))
        XCTAssertEqual(request.message(timeZone: utc), "Avec ce bolus, ta glycémie est prévue à 62 mg/dL au plus bas. Seuls les glucides déjà "
                       + "enregistrés sont comptés.\n\nSi tu valides : 3 U tout de suite, puis 3 U comme prévu.\n\nSans réponse à "
                       + "\(LoopActions.time(at(31), utc)), le bolus est annulé.")
        XCTAssertEqual(r.record?.note, "Glycémie prévue à 62 mg/dL : ta validation est demandée, rien ne part sans elle.")
        XCTAssertEqual(request.cancelledText(why: "annulé à ta demande"),
                       "Aucune insuline envoyée, 6 U annulées : annulé à ta demande. Ouvre l'écran Bolus si tu veux une dose.")
    }

    func testCardAndTexts() throws {
        let r = runner(), b = Box()
        start(r, forecastAfter: t0)
        tick(r, b, 1, forecast: 69.6)
        let card = try XCTUnwrap(SplitBolusStatus(record: r.record, now: at(1), timeZone: utc))
        XCTAssertEqual(card.title, "Bolus duo à valider")
        XCTAssertTrue(card.needsValidation)
        XCTAssertEqual(card.next, "3,00 U à valider avant \(LoopActions.time(at(31), utc))")
        XCTAssertTrue(try XCTUnwrap(r.bolusScreenNotice).hasPrefix("Bolus duo en attente de ta validation : 6 U"))
        let request = try XCTUnwrap(r.pendingValidation(now: at(1)))
        XCTAssertEqual(request.forecastText, "à 69 mg/dL", "jamais « 70 » pour une prévision sous 70")
        XCTAssertEqual(request.message(timeZone: utc), "Avec ce repas et ce bolus, ta glycémie est prévue à 69 mg/dL au plus bas.\n\n"
                       + "Si tu valides : 3 U tout de suite, puis 3 U comme prévu.\n\nSans réponse à \(LoopActions.time(at(31), utc)), le bolus est annulé.")
        XCTAssertEqual(request.refuseLabel, "Annuler le bolus")
        XCTAssertEqual(request.waitingText, "Glycémie prévue à 69 mg/dL malgré ce repas : ta validation est demandée, rien ne part sans elle.")
        XCTAssertTrue(request.cancelledText(why: "x").hasSuffix("Glucides enregistrés dans Loop ; ouvre l'écran Bolus si tu veux une dose."))
        XCTAssertTrue(r.acceptValidation(request, now: at(2)))
        XCTAssertEqual(SplitBolusStatus(record: r.record, now: at(2))?.needsValidation, false)
        tick(r, b, 2, forecast: 69.6)
        tick(r, b, 33, forecast: 35)
        let second = try XCTUnwrap(r.pendingValidation(now: at(33)))
        XCTAssertEqual(second.forecastText, "sous 40 mg/dL")
        XCTAssertEqual(second.refuseLabel, "Annuler le reste")
        XCTAssertTrue(second.message(timeZone: utc).contains("Si tu valides : 3 U tout de suite. Déjà envoyé : 3 U."), second.message(timeZone: utc))
        XCTAssertTrue(AlertsCatalog.isEssential("loopv4.splitValidation"))
        XCTAssertNotNil(AlertsCatalog.entry(for: "loopv4.splitValidation.result"))
    }
}
