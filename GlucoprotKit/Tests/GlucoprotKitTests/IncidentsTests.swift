import XCTest
@testable import GlucoprotKit

/// Données fictives seulement.
final class IncidentsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)
    private let days = 14
    private var since: Date { now.addingTimeInterval(-14 * 86_400) }

    /// Une mesure toutes les 5 minutes sur toute la fenêtre.
    private func readings() -> [GlucoseReading] {
        stride(from: 0.0, through: 14 * 86_400, by: 300).map {
            GlucoseReading(date: since.addingTimeInterval($0), mgdl: 100, source: .loop)
        }
    }

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    /// Rien d'enregistré : aucune ligne, mais l'absence des données de Loop est dite.
    func testNothingRecordedGivesNoIncidentAndSaysWhatIsMissing() {
        var inputs = Incidents.Inputs()
        inputs.readings = readings()
        let journal = Incidents.make(inputs, days: days, now: now)
        XCTAssertTrue(journal.incidents.isEmpty)
        XCTAssertTrue(journal.notes.isEmpty)
        XCTAssertEqual(journal.missing, [Incidents.loopMissing])
        // Loop fournit ses données, sans incident : plus rien ne manque.
        inputs.loop = CareReportLoopData()
        XCTAssertTrue(Incidents.make(inputs, days: days, now: now).missing.isEmpty)
    }

    func testEveryRowHasSourceDateAndWhatIsMissing() {
        var inputs = Incidents.Inputs()
        inputs.suspectIntervals = [DateInterval(start: ago(600), duration: 60)]
        inputs.sensorFaultySince = ago(10)
        inputs.messages = [InboxMessage(date: ago(8), kind: .hypo, title: "Message fictif", body: "", urgent: false),
                           InboxMessage(date: since.addingTimeInterval(-500), kind: .hypo, title: "Trop ancien", body: "", urgent: false)]
        inputs.pilotHistory = [PilotPeriod(start: since, end: ago(7), label: "PDM"),
                               PilotPeriod(start: ago(7), end: now, label: "Boucle ouverte")]
        inputs.journal = .read(.init(failures: [.init(date: ago(5), text: "essai fictif")]))
        inputs.loop = CareReportLoopData(cuts: [(start: ago(90), end: ago(60), reason: "Coupure déclarée, reprise demandée")],
                                         patchChanges: [ago(300)], sensorChanges: [ago(400)],
                                         gaps: [(DateInterval(start: ago(200), end: ago(150)), "Pompe non lue"),
                                                (DateInterval(start: ago(140), end: ago(100)), "Sans boucle")])
        let rows = Incidents.make(inputs, days: days, now: now).incidents
        XCTAssertEqual(Set(rows.map(\.category)), Set(Incident.Category.allCases))
        XCTAssertFalse(rows.contains { $0.title == "Trop ancien" })
        XCTAssertTrue(rows.allSatisfy { !$0.source.isEmpty && !$0.missing.isEmpty })
        XCTAssertEqual(rows.map(\.date), rows.map(\.date).sorted(by: >))
        XCTAssertEqual(rows.map(\.title), [
            "Enregistrement de repas interrompu : essai fictif",
            "Pilotage : PDM, puis Boucle ouverte",
            "Message fictif",
            "Capteur déclaré défaillant",
            "Coupure ou suspension de la basale : Coupure déclarée, reprise demandée",
            "Aucune boucle de Loop pendant plus de 30 minutes",
            "Pompe non lue",
            "Changement de patch",
            "Changement de capteur",
            "Capteur jugé suspect",
            "Aucune mesure du capteur",
        ])
        // Sans aucune mesure, toute la fenêtre est signalée : le début peut être plus ancien et rien n'est revenu.
        let gap = rows.last
        XCTAssertEqual(gap?.date, since)
        XCTAssertEqual(gap?.ongoing, true)
        XCTAssertEqual(gap?.startsBeforeWindow, true)
        XCTAssertNil(gap?.end)
        XCTAssertEqual(rows.first { $0.title == "Pompe non lue" }?.end, ago(150))
        XCTAssertEqual(rows.first { $0.title == "Capteur déclaré défaillant" }?.ongoing, true)
    }

    /// Une même ligne donnée deux fois n'apparaît qu'une fois.
    func testNoDuplicateRow() {
        var inputs = Incidents.Inputs()
        inputs.readings = readings()
        let message = InboxMessage(date: ago(8), kind: .other, title: "Message fictif", body: "", urgent: false)
        inputs.messages = [message, message]
        inputs.loop = CareReportLoopData(discrepancyLines: ["26 décembre à 10:00 : écart fictif", "26 décembre à 10:00 : écart fictif"],
                                         patchChanges: [ago(300), ago(300)],
                                         gaps: [(DateInterval(start: ago(200), end: ago(150)), "Pompe non lue"),
                                                (DateInterval(start: ago(200), end: ago(150)), "Pompe non lue")])
        let journal = Incidents.make(inputs, days: days, now: now)
        XCTAssertEqual(journal.incidents.map(\.title), ["Message fictif", "Pompe non lue", "Changement de patch"])
        XCTAssertEqual(journal.notes.map(\.text), ["26 décembre à 10:00 : écart fictif"])
    }

    /// Les lignes que Loop donne en texte restent du texte : aucune heure n'en est tirée.
    func testLoopTextLinesKeepTheirTextAndLimitsAreSaid() {
        var inputs = Incidents.Inputs()
        inputs.readings = readings()
        inputs.loop = CareReportLoopData(discrepancyLines: ["26 décembre : écart fictif"],
                                         pumpAlarmLines: ["25 décembre à 08:00 : fin de basale fictive"],
                                         alertLines: ["Alertes de prévision basse : non journalisées"],
                                         limits: ["Alarmes : non décodées"])
        let journal = Incidents.make(inputs, days: days, now: now)
        XCTAssertTrue(journal.incidents.isEmpty)
        XCTAssertEqual(journal.notes, [
            IncidentNote(category: .pump, text: "25 décembre à 08:00 : fin de basale fictive",
                         source: "Fins de basale lues dans l’historique de la pompe par Loop"),
            IncidentNote(category: .pump, text: "26 décembre : écart fictif", source: "Écarts relevés par la vérification de la pompe"),
        ])
        // Une alerte « non journalisée » est une limite, pas un incident.
        XCTAssertEqual(journal.loopLimits, ["Alarmes : non décodées", "Alertes de prévision basse : non journalisées"])
        inputs.loop?.alertLines = ["26 décembre à 03:00 : alerte fictive"]
        XCTAssertEqual(Incidents.make(inputs, days: days, now: now).notes.last,
                       IncidentNote(category: .message, text: "26 décembre à 03:00 : alerte fictive", source: "Alertes journalisées par Loop"))
    }

    /// Une source illisible est dite, elle ne passe jamais pour une source vide.
    func testUnreadableSourcesAreSaid() {
        var inputs = Incidents.Inputs()
        inputs.readings = readings()
        inputs.loop = CareReportLoopData()
        inputs.messagesUnreadable = true
        inputs.journal = .unreadable
        XCTAssertEqual(Incidents.make(inputs, days: days, now: now).missing, [
            "La liste des messages est illisible : aucun message n’est listé.",
            "Le journal des étapes du repas est illisible : les enregistrements de repas interrompus ne sont pas listés.",
        ])
        inputs.messagesUnreadable = false
        inputs.journal = .read(.init(unreadableLines: 2))
        XCTAssertEqual(Incidents.make(inputs, days: days, now: now).missing,
                       ["Lignes illisibles dans le journal des étapes du repas : 2."])
        XCTAssertFalse(Incidents.unreadable(nil, loaded: 0))
        XCTAssertFalse(Incidents.unreadable(Data("[]".utf8), loaded: 0))
        XCTAssertTrue(Incidents.unreadable(Data("{illisible".utf8), loaded: 0))
        // Des messages ont été lus : la liste n'est pas illisible, quel que soit son format.
        XCTAssertFalse(Incidents.unreadable(Data("{illisible".utf8), loaded: 3))
    }

    /// Une coupure sans fin est donnée comme en cours, sans heure de fin inventée.
    func testOngoingCutHasNoEnd() {
        var inputs = Incidents.Inputs()
        inputs.readings = readings()
        inputs.loop = CareReportLoopData(cuts: [(start: ago(30), end: nil, reason: "Suspension de la pompe, en cours")])
        let row = Incidents.make(inputs, days: days, now: now).incidents.first
        XCTAssertEqual(row?.category, .state)
        XCTAssertNil(row?.end)
        XCTAssertEqual(row?.ongoing, true)
        XCTAssertEqual(row?.missing, "La fin n’est pas notée : la coupure est donnée comme en cours.")
    }

    func testWhenTextSaysOngoingAndOlderStart() {
        let instant = Incident(date: ago(10), category: .message, title: "t", source: "s", missing: "m")
        XCTAssertTrue(IncidentRow.when(instant).hasPrefix("Le "))
        let period = Incident(date: ago(90), end: ago(60), category: .pump, title: "t", source: "s", missing: "m")
        XCTAssertTrue(IncidentRow.when(period).hasPrefix("Du "))
        XCTAssertTrue(IncidentRow.when(period).contains(" au "))
        let ongoing = Incident(date: ago(90), ongoing: true, category: .state, title: "t", source: "s", missing: "m")
        XCTAssertTrue(IncidentRow.when(ongoing).hasPrefix("Depuis le "))
        XCTAssertTrue(IncidentRow.when(ongoing).hasSuffix(", toujours en cours"))
        let older = Incident(date: since, ongoing: true, startsBeforeWindow: true, category: .data, title: "t", source: "s", missing: "m")
        XCTAssertTrue(IncidentRow.when(older).contains(" au moins"))
    }
}
