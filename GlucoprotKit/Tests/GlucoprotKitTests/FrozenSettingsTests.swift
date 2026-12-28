import XCTest
@testable import GlucoprotKit

/// V106 lot Q : écran « Réglages figés et propositions ». Valeurs fictives seulement.
@MainActor
final class FrozenSettingsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86400

    /// Faux moteur : note ce que l'écran lui demande.
    private final class FakeBridge: FrozenSettingsBridge {
        var calls: [String] = []
        var historyCounts: [Int] = []
        /// Réponse de l'identification : nil quand elle réussit, sinon le message de refus.
        var identification: String?
        var reasons: [String] = []

        func frozenSettings() -> LoopFrozenSettings? { nil }

        func authenticateSettingChange(_ reason: String) async -> String? {
            reasons.append(reason)
            return identification
        }

        func applySettingProposal(_ id: UUID, history: [(date: Date, mgdl: Double)]) -> String {
            calls.append("appliquer \(id.uuidString)")
            historyCounts.append(history.count)
            return "Réglage appliqué."
        }

        func dismissSettingProposal(_ id: UUID) { calls.append("écarter \(id.uuidString)") }

        func rollBackSetting(_ id: UUID, history: [(date: Date, mgdl: Double)]) -> String {
            calls.append("revenir \(id.uuidString)")
            historyCounts.append(history.count)
            return "Valeur précédente rétablie."
        }
    }

    private func proposal() -> LoopFrozenSettings.Proposal {
        LoopFrozenSettings.Proposal(id: UUID(), date: now, label: "Réglage fictif", from: "30 %", to: "35 %",
                                    reason: "Raison fictive.", note: "Note fictive.",
                                    confirmText: "Texte de confirmation fictif.")
    }

    private func entry() -> LoopFrozenSettings.Entry {
        LoopFrozenSettings.Entry(id: UUID(), date: now, text: "Réglage fictif : 30 % → 35 %", status: "Statut fictif.",
                                 canRollBack: true, rollbackText: "Texte de retour fictif.")
    }

    func testHistoryKeepsSensorReadingsOfTheLastFourWeeks() {
        let readings = [
            GlucoseReading(date: now.addingTimeInterval(-40 * day), mgdl: 100, source: .loop),   // trop ancienne
            GlucoseReading(date: now.addingTimeInterval(-20 * day), mgdl: 110, source: .loop),
            GlucoseReading(date: now.addingTimeInterval(-10 * day), mgdl: 120, source: .libre),
            GlucoseReading(date: now.addingTimeInterval(-3600), mgdl: 130, source: .manual),     // saisie au doigt
            GlucoseReading(date: now.addingTimeInterval(-600), mgdl: .nan, source: .loop),       // valeur non finie
            GlucoseReading(date: now.addingTimeInterval(600), mgdl: 140, source: .loop),         // dans le futur
        ]
        let history = FrozenSettingsView.history(readings, now: now)
        XCTAssertEqual(history.map(\.mgdl), [110, 120])
        XCTAssertEqual(history.map(\.date), [now.addingTimeInterval(-20 * day), now.addingTimeInterval(-10 * day)])
        XCTAssertTrue(FrozenSettingsView.history([], now: now).isEmpty)
    }

    func testEveryChangeAsksForConfirmationWithTheTextOfTheEngine() {
        let p = proposal(), e = entry()
        let apply = FrozenSettingsAction.apply(p)
        XCTAssertEqual(apply.kind, .apply)
        XCTAssertEqual(apply.id, p.id)
        XCTAssertEqual(apply.title, "Appliquer ce réglage ?")
        XCTAssertEqual(apply.button, "Appliquer")
        XCTAssertEqual(apply.text, "Texte de confirmation fictif.")
        let back = FrozenSettingsAction.rollBack(e)
        XCTAssertEqual(back.kind, .rollBack)
        XCTAssertEqual(back.id, e.id)
        XCTAssertEqual(back.title, "Revenir à la valeur précédente ?")
        XCTAssertEqual(back.button, "Revenir en arrière")
        XCTAssertEqual(back.text, "Texte de retour fictif.")
    }

    func testConfirmedAndIdentifiedActionReachesTheEngineWithTheGlucoseHistory() async {
        let bridge = FakeBridge()
        let p = proposal(), e = entry()
        let history = [(date: now, mgdl: 120.0), (date: now.addingTimeInterval(300), mgdl: 125.0)]
        let applied = await FrozenSettingsAction.apply(p).run(on: bridge, history: history)
        XCTAssertEqual(applied, "Réglage appliqué.")
        let restored = await FrozenSettingsAction.rollBack(e).run(on: bridge, history: history)
        XCTAssertEqual(restored, "Valeur précédente rétablie.")
        XCTAssertEqual(bridge.calls, ["appliquer \(p.id.uuidString)", "revenir \(e.id.uuidString)"])
        XCTAssertEqual(bridge.historyCounts, [2, 2])
        // L'identification est demandée une fois par action, avec une raison qui dit ce qui va changer.
        XCTAssertEqual(bridge.reasons, ["Appliquer un réglage du moteur Gluciprote",
                                        "Rétablir la valeur précédente d’un réglage du moteur Gluciprote"])
    }

    /// Un réglage du moteur change les doses automatiques : comme pour le mode de boucle ou le détecteur de
    /// repas, la confirmation ne suffit pas. Sans identification réussie (Face ID ou code de l'iPhone), le moteur
    /// n'est jamais appelé et l'écran affiche le refus.
    func testWithoutIdentificationNothingReachesTheEngine() async {
        let bridge = FakeBridge()
        bridge.identification = "Identification refusée ou annulée : aucun réglage n’a changé."
        let history = [(date: now, mgdl: 120.0)]
        let applied = await FrozenSettingsAction.apply(proposal()).run(on: bridge, history: history)
        XCTAssertEqual(applied, "Identification refusée ou annulée : aucun réglage n’a changé.")
        let restored = await FrozenSettingsAction.rollBack(entry()).run(on: bridge, history: history)
        XCTAssertEqual(restored, "Identification refusée ou annulée : aucun réglage n’a changé.")
        XCTAssertEqual(bridge.calls, [])
        XCTAssertEqual(bridge.historyCounts, [])
        XCTAssertEqual(bridge.reasons.count, 2)
    }

    func testWeeklyRuleIsAlwaysShown() {
        XCTAssertEqual(FrozenSettingsView.weeklyText(nextAllowed: nil),
                       "Un seul changement par semaine, surveillé pendant 7 jours.")
        let text = FrozenSettingsView.weeklyText(nextAllowed: now)
        XCTAssertTrue(text.hasPrefix("Un seul changement par semaine, surveillé pendant 7 jours. Prochain changement possible le "),
                      text)
        XCTAssertTrue(text.hasSuffix("."), text)
    }

    func testChangeDateTextSaysWhenTheValueIsTheOriginalOne() {
        XCTAssertEqual(FrozenSettingsView.changedText(nil), "Valeur d'origine")
        XCTAssertTrue(FrozenSettingsView.changedText(now).hasPrefix("Dernier changement le "))
    }
}
