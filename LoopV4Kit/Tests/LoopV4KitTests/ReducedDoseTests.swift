import XCTest
@testable import LoopV4Kit

/// V104 (lot F) : « Dose à confirmer » réduite. Valeurs fictives.
final class ReducedDoseTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let utc = TimeZone(identifier: "UTC")!
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("reduced-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    private var url: URL { dir.appendingPathComponent("reduced-dose.json") }

    private func card(_ requested: Double = 6, sent: Double = 2, at offset: TimeInterval = 0) -> ReducedDose {
        ReducedDose(requested: requested, requestedAt: t0.addingTimeInterval(offset), alreadySent: sent,
                    remaining: max(0, requested - sent), now: t0.addingTimeInterval(offset + 600))
    }

    func testReading() {
        XCTAssertEqual(ReducedDose.reading(requested: 6, bolusSince: 0, partsSince: 0), .unchanged)
        XCTAssertEqual(ReducedDose.reading(requested: 6.03, bolusSince: 0, partsSince: -2), .unchanged)
        XCTAssertEqual(ReducedDose.reading(requested: 6, bolusSince: 2, partsSince: 0), .reduced(remaining: 4, alreadySent: 2))
        // Parts pas encore lues : la plus grande des deux mesures, jamais leur somme.
        XCTAssertEqual(ReducedDose.reading(requested: 6, bolusSince: 1, partsSince: 2), .reduced(remaining: 4, alreadySent: 2))
        XCTAssertEqual(ReducedDose.reading(requested: 6, bolusSince: 2, partsSince: 2), .reduced(remaining: 4, alreadySent: 2))
        XCTAssertEqual(ReducedDose.reading(requested: 6, bolusSince: 8, partsSince: 0), .reduced(remaining: 0, alreadySent: 8))
        XCTAssertEqual(ReducedDose.reading(requested: 6, bolusSince: nil, partsSince: 2), .unreadable)
        XCTAssertEqual(ReducedDose.reading(requested: 6, bolusSince: .nan, partsSince: 0), .unreadable)
    }

    func testTexts() {
        var dose = card()
        dose.sentTimes = [dose.requestedAt.addingTimeInterval(240)]
        let at = LoopActions.time(t0, utc), later = LoopActions.time(t0.addingTimeInterval(240), utc)
        XCTAssertEqual(dose.screenNotice(timeZone: utc), "6 U demandées à \(at), 2 U déjà parties depuis : reste 4 U")
        XCTAssertEqual(dose.requestedText(timeZone: utc), "Demandé : 6 U à \(at)")
        XCTAssertEqual(dose.alreadySentText(timeZone: utc), "Déjà parti entre-temps : 2 U (à \(later))")
        XCTAssertEqual(dose.remainingText, "Reste proposé : 4 U")
        dose.sentTimes = nil
        XCTAssertEqual(dose.alreadySentText(timeZone: utc), "Déjà parti entre-temps : 2 U")
    }

    func testOutcomeTexts() {
        var dose = card()
        let now = dose.stateAt
        func text(_ outcome: ReducedDose.Outcome) -> String {
            dose.state = outcome.rawValue
            return dose.outcomeText(now: now, timeZone: utc)
        }
        XCTAssertEqual(text(.awaiting), "En attente de ta confirmation dans l'écran Bolus")
        XCTAssertEqual(text(.sending), "Confirmé, en attente de la réponse de la pompe")
        XCTAssertEqual(text(.notSent), "Non parti : écran fermé sans confirmer")
        XCTAssertEqual(text(.toVerify), "À vérifier dans le Log")
        XCTAssertEqual(text(.duo), "Lancé en bolus duo")
        XCTAssertEqual(text(.square), "Lancé en bolus carré")
        XCTAssertEqual(text(.nothingLeft), "Rien de plus à envoyer")
        dose.confirmedUnits = 3
        XCTAssertEqual(text(.sent), "Parti : 3 U à \(LoopActions.time(now, utc)), accepté par la pompe")
        XCTAssertEqual(text(.toVerify), "À vérifier dans le Log : la pompe n'a pas confirmé")
        XCTAssertEqual(text(.notSent), "Non parti : la pompe n'a rien reçu")
        // Écran jamais ouvert ni confirmé, 30 min après : rien n'a été remis à la pompe.
        dose.confirmedUnits = nil
        dose.state = ReducedDose.Outcome.awaiting.rawValue
        XCTAssertEqual(dose.outcomeText(now: now.addingTimeInterval(1800), timeZone: utc), "Jamais confirmée dans l'écran Bolus : vérifie le Log")
        dose.state = "inconnu"
        XCTAssertEqual(dose.outcome(now: now), .toVerify)
        XCTAssertEqual(card(6, sent: 6).outcome(now: now), .nothingLeft)
    }

    func testNoAnswerAfterThirtyMinutes() {
        var dose = card()
        for state in [ReducedDose.Outcome.awaiting, .sending] {
            dose.state = state.rawValue
            XCTAssertEqual(dose.outcome(now: dose.stateAt.addingTimeInterval(1799)), state)
            XCTAssertEqual(dose.outcome(now: dose.stateAt.addingTimeInterval(1800)), .toVerify)
        }
        dose.state = ReducedDose.Outcome.notSent.rawValue
        XCTAssertEqual(dose.outcome(now: dose.stateAt.addingTimeInterval(86_400)), .notSent)
    }

    func testSeveralCardsSurviveRelaunchNewestFirst() {
        let store = ReducedDoseLedger(fileURL: url)
        XCTAssertTrue(store.cards.isEmpty)
        let first = store.record(card()), second = store.record(card(5, at: 60))
        let relaunched = ReducedDoseLedger(fileURL: url)
        XCTAssertEqual(relaunched.cards.map(\.id), [second, first])
        relaunched.dismiss(second)
        XCTAssertEqual(ReducedDoseLedger(fileURL: url).cards.map(\.id), [first])
    }

    func testReopenUpdatesTheSameOpenCardOnly() {
        let store = ReducedDoseLedger(fileURL: url)
        let first = store.record(card())
        XCTAssertEqual(store.record(card(6, sent: 3)), first)
        XCTAssertEqual(store.cards.map(\.remaining), [3])
        store.sending(first, units: 3, now: t0)
        XCTAssertNotEqual(store.record(card(6, sent: 4)), first)
        XCTAssertEqual(store.cards.count, 2)
    }

    func testSentOnlyWhenThePumpAccepts() {
        let store = ReducedDoseLedger(fileURL: url)
        let id = store.record(card())
        store.sending(id, units: 3, now: t0)
        XCTAssertEqual(store.cards[0].outcome(now: t0), .sending)
        // Fermer l'écran après confirmation n'est pas un renoncement.
        store.editorClosed(id, now: t0)
        XCTAssertEqual(store.cards[0].outcome(now: t0), .sending)
        store.sendResult(id, accepted: true, now: t0)
        XCTAssertEqual(store.cards[0].outcome(now: t0), .sent)
        XCTAssertEqual(store.cards[0].confirmedUnits, 3)

        let other = store.record(card(5, at: 60))
        store.sending(other, units: 3, now: t0)
        store.sendResult(other, accepted: false, now: t0)
        XCTAssertEqual(store.cards[0].outcome(now: t0), .toVerify)

        // Pompe jamais jointe : rien n'est parti ; la même demande rouverte reprend sa carte.
        let unreachable = store.record(card(4, at: 120))
        store.sending(unreachable, units: 3, now: t0)
        store.sendResult(unreachable, accepted: false, nothingSent: true, now: t0)
        XCTAssertEqual(store.cards[0].outcome(now: t0), .notSent)
        XCTAssertEqual(store.record(card(4, at: 120)), unreachable)
        XCTAssertNil(store.cards[0].confirmedUnits)
    }

    func testClosedWithoutConfirmingAndSplit() {
        let store = ReducedDoseLedger(fileURL: url)
        let id = store.record(card())
        store.editorClosed(id, now: t0)
        store.editorClosed(id, now: t0)
        XCTAssertEqual(store.cards[0].outcome(now: t0), .notSent)
        store.splitStarted(id, square: false, now: t0)
        store.editorClosed(id, now: t0)
        XCTAssertEqual(store.cards[0].outcome(now: t0), .duo)
        store.splitStarted(id, square: true, now: t0)
        XCTAssertEqual(store.cards[0].outcome(now: t0), .square)
    }

    func testUnreadableFileIsSetAsideNotErased() throws {
        try Data("pas du JSON".utf8).write(to: url)
        let store = ReducedDoseLedger(fileURL: url)
        XCTAssertTrue(store.cards.isEmpty)
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("illisible") }
        XCTAssertEqual(aside.count, 1)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(aside[0])), Data("pas du JSON".utf8))
        store.record(card())
        XCTAssertEqual(store.cards.count, 1)
    }

    /// Fichier sans les champs facultatifs (la V103 n'écrit pas ce fichier : type nouveau).
    func testDecodesWithoutOptionalFields() throws {
        let json = #"[{"id":"00000000-0000-0000-0000-000000000001","requested":6,"requestedAt":0,"alreadySent":2,"remaining":4,"reducedAt":0,"state":"awaiting","stateAt":0}]"#
        try Data(json.utf8).write(to: url)
        let cards = ReducedDoseLedger(fileURL: url).cards
        XCTAssertEqual(cards.count, 1)
        XCTAssertNil(cards[0].sentTimes)
        XCTAssertNil(cards[0].confirmedUnits)
    }
}
