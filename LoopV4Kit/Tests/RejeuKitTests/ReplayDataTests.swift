import XCTest
@testable import LoopV4Kit
@testable import RejeuKit

/// Lecture des journaux : fichiers fictifs écrits dans un dossier temporaire, aucun relevé réel.
final class ReplayDataTests: XCTestCase {
    private var dir: URL!
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 15) -> Date { ReplayFixtures.at(hour, minute, day: day) }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rejeu-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func write(_ lines: [String], _ name: String) throws {
        try (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func line(_ op: String, _ entry: InsulinLogEntry) throws -> String {
        let json = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        return "{\"op\":\"\(op)\",\"entry\":\(json)}"
    }

    private func action(_ date: Date, _ kind: String, units: Double? = nil, reason: String? = nil, automatic: Bool? = nil,
                        path: String? = nil, simulated: Bool = false) -> ActionLine {
        ActionLine(date: date, kind: kind, simulated: simulated, units: units, reason: reason, automatic: automatic, path: path)
    }

    private func bolus(_ id: String, _ date: Date, _ units: Double, automatic: Bool = true, declared: Bool = false) -> InsulinLogEntry {
        InsulinLogEntry(id: id, date: date, kind: .bolus, units: units, declared: declared, automatic: automatic)
    }

    /// Fichiers par jour : la dernière ligne d'un identifiant fait foi, même dans un autre fichier de jour.
    func testInsulinLogKeepsTheLastLinePerIdentifier() throws {
        try write([try line("add", bolus("a", at(10, day: 14), 1)), try line("add", bolus("b", at(11, day: 14), 2))],
                  "insulin-2026-12-14.jsonl")
        try write([try line("edit", bolus("a", at(10, day: 14), 1.2)), "ligne illisible"], "insulin-2026-12-15.jsonl")
        let log = ReplayData.insulinLog(directory: dir)
        XCTAssertEqual(log.map(\.id), ["a", "b"])
        XCTAssertEqual(log.first?.units, 1.2)
    }

    /// Vérité des doses : journal des actions ET journal d'insuline ; les lignes « corrigée d'après la pompe » ne
    /// retirent rien ; un reste décidé par l'utilisateur n'est pas une part automatique.
    func testRealDosesNeedBothJournalsAndIgnorePumpCorrections() {
        let insulin = [bolus("c1", at(10).addingTimeInterval(-2), 1), bolus("p1", at(12), 0.5), bolus("r1", at(13), 3),
                       bolus("d1", at(9), 4, automatic: false, declared: true),
                       InsulinLogEntry(id: "verif-pompe-c1", date: at(10, 1), kind: .pumpCorrection, units: -1, declared: false)]
        let actions = [
            action(at(10), "bolusValidated", units: 1, reason: "1 U envoyés : glycémie 230 mg/dL, prévue 240 dans 30 min.", automatic: true),
            action(at(11), "bolusValidated", units: 0.8, reason: "0,8 U envoyés : glycémie 220 mg/dL, prévue 230 dans 30 min.", automatic: true),
            action(at(12), "bolusValidated", units: 0.5, reason: "0,5 U envoyés : part du repas automatique.", path: "automaticPart"),
            action(at(13), "bolusValidated", units: 3, reason: "3 U envoyés : part du repas automatique.", path: "enteredMeal"),
            action(at(14), "bolusValidated", units: 2, reason: "2 U envoyés : glycémie 250 mg/dL, prévue 250 dans 30 min.",
                   automatic: true, simulated: true)]
        let real = ReplayData.realDoses(actions: actions, insulin: insulin, days: ["2026-12-15"])
        XCTAssertEqual(real.corrections, [RealDose(date: at(10), units: 1)])
        XCTAssertEqual(real.correctionsWithoutBolus, 1)
        XCTAssertEqual(real.mealParts, [RealDose(date: at(12), units: 0.5)])
        XCTAssertEqual(real.ignoredPumpCorrections, 1)
        XCTAssertEqual(real.automaticBolusCount, 3)
        XCTAssertEqual(real.automaticBolusUnits, 4.5, accuracy: 1e-9)
    }

    /// Gestes de l'utilisateur lus dans le journal des actions.
    func testEventsReadUserGesturesFromTheActionLog() {
        let stopped = "Repas automatique terminé : \(AutoMealDosing.EndReason.userStopped.label) ; 1 U envoyés sur 3 U estimés."
        let actions = [
            action(at(7), "mealProposed", units: 7.55, reason: "Je mange : repas habituel, 9,5 U par l'écran Bolus, 0,75 U déjà envoyés par le repas automatique ; suite à la montée jusqu'à 7,55 U au total, pendant 2 h."),
            action(at(8), "mealProposed", units: 10.94, reason: "Je mange : restaurant, 12 U par l'écran Bolus ; suite à la montée jusqu'à 10,94 U au total, pendant 3 h."),
            action(at(9), "mealProposed", units: 1.8, reason: "Repas automatique démarré : déjeuner vers 12:00, dose estimée 1,8 U pour 0 g."),
            action(at(10), "bolusValidated", units: 4, reason: "4 U envoyés : repas saisi dans Gluciprote."),
            action(at(11), "bolusValidated", units: 3, reason: "3 U envoyés : part du repas automatique.", path: "enteredMeal"),
            action(at(12), "bolusValidated", units: 0.5, reason: "0,5 U envoyés : part du repas automatique.", path: "automaticPart"),
            action(at(13), "bolusValidated", units: 1, reason: "1 U envoyés : glycémie 230 mg/dL, prévue 240 dans 30 min.", automatic: true),
            action(at(14), "bolusRefused"), action(at(15), "bolusExpired"), action(at(16), "snackQuestion"),
            action(at(17), "mealStopped", reason: stopped),
            action(at(18), "bolusRefused", simulated: true)]
        // « repas habituel » contient déjà « h » : c'est le dernier « h » qui porte la durée.
        XCTAssertEqual(ReplayData.number(in: "Je mange : repas habituel, pendant 3 h.", after: "pendant ", before: " h"), 3)
        let events = ReplayData.events(actions: actions)
        XCTAssertEqual(events, [
            .announcedMeal(.init(date: at(7), type: .usual, estimatedUnits: 7.55, baselineGlucose: nil, sentFirst: 9.5,
                                 alreadySent: 0.75, window: 2 * 3600)),
            .announcedMeal(.init(date: at(8), type: .restaurant, estimatedUnits: 10.94, baselineGlucose: nil, sentFirst: 12,
                                 alreadySent: 0, window: 3 * 3600)),
            .userDose(date: at(10), units: 4, inEpisode: false),
            .userDose(date: at(11), units: 3, inEpisode: true),
            .closedProposal(date: at(14)), .closedProposal(date: at(15)), .snackAsked(date: at(16)),
            .userStopped(date: at(17))])
    }

    /// Réglages : seules les adoptions acceptées, dans l'ordre du temps.
    func testSettingsHistoryKeepsAcceptedAdoptions() throws {
        let adopted = AlgorithmSettings(version: 7, preBolusShare: 0.35)
        let json = String(decoding: try JSONEncoder().encode(adopted), as: UTF8.self)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("reglages"), withIntermediateDirectories: true)
        let text = "{\"format\":1,\"current\":\(json),\"history\":[{\"date\":\(at(12).timeIntervalSinceReferenceDate),\"accepted\":true,\"settings\":\(json)},"
            + "{\"date\":\(at(13).timeIntervalSinceReferenceDate),\"accepted\":false,\"settings\":\(json)}]}"
        try text.write(to: dir.appendingPathComponent("reglages/algorithm-settings.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(ReplayData.settingsHistory(dataDirectory: dir), [SettingsAdoption(date: at(12), settings: adopted)])
        XCTAssertEqual(ReplayData.settings(dataDirectory: dir), adopted)
    }

    /// Aucun relevé ne s'écrit dans un dépôt Git.
    func testOutputIsRefusedInsideAGitWorkTree() throws {
        XCTAssertFalse(ReplayData.isInsideGitWorkTree(dir.appendingPathComponent("sortie")))
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        XCTAssertTrue(ReplayData.isInsideGitWorkTree(dir.appendingPathComponent("a/b/sortie")))
    }

    func testDaysOfAWindow() {
        XCTAssertEqual(ReplayData.days(from: "2026-12-30", to: "2027-01-02"), ["2026-12-30", "2026-12-31", "2027-01-01", "2027-01-02"])
        XCTAssertTrue(ReplayData.days(from: "2027-01-02", to: "2026-12-30").isEmpty)
        XCTAssertTrue(ReplayData.days(from: "hier", to: "demain").isEmpty)
    }

    /// Résumé des pistes : il dit d'abord si la fidélité manque, puis donne la population sous le verrou V4.
    func testTrackSummarySaysWhenNothingIsReliable() {
        let inputs = (0..<10).map { ReplayFixtures.input(at(15).addingTimeInterval(Double($0) * 300), correction: 4) }
        let measure = ReplayRunner.measure(inputs, config: ReplayConfig(), variants: [.reference, .p1Single])
        let unreliable = ReplayReport.tracks(base: measure.base, tracks: measure.tracks, reliable: false)
        XCTAssertTrue(unreliable.hasPrefix("Mesure des pistes : la fidélité n'est PAS atteinte, AUCUN chiffre ci-dessous n'est fiable."))
        let reliable = ReplayReport.tracks(base: measure.base, tracks: measure.tracks, reliable: true)
        XCTAssertFalse(reliable.contains("AUCUN chiffre"))
        XCTAssertTrue(reliable.contains("Refus automatiques : aucune dose changée."))
        XCTAssertTrue(reliable.contains("Boucles pilotées avec plus de 8 U d'insuline active (verrou V4) dans le rejeu de base : 0 sur 10 boucles pilotées."))

        // Détail daté (dossier de mesure) : seules les doses changées y figurent, puis le tableau par jour.
        let sections = ReplayReport.trackDetail(base: measure.base, tracks: measure.tracks).components(separatedBy: "=== ")
        XCTAssertEqual(sections.count, 3)
        XCTAssertTrue(sections[1].hasPrefix("référence\nAucune dose changée."))
        XCTAssertTrue(sections[2].hasPrefix("P1 une seule réduction\nDoses changées :\n  2026-12-15 15:00:00 correction "))
        XCTAssertTrue(sections[2].contains(" dans la base ; correction "))
        XCTAssertTrue(sections[2].contains(" avec la piste"))
        XCTAssertTrue(sections[2].contains("\n  2026-12-15 : "))
        XCTAssertTrue(sections[2].contains("Glycémie la plus basse sur la fenêtre : réelle 250 mg/dL"))
    }

    /// Sous le verrou V4, le résumé d'une piste compte les boucles par issue, sans valeur.
    func testTrackSummaryCountsLoopsUnderV4() {
        let inputs = (0..<4).map { ReplayFixtures.input(at(15).addingTimeInterval(Double($0) * 300), iob: 9, correction: 4) }
        let measure = ReplayRunner.measure(inputs, config: ReplayConfig(), variants: [.p3])
        let text = ReplayReport.tracks(base: measure.base, tracks: measure.tracks, reliable: true)
        XCTAssertTrue(text.contains("dans le rejeu de base : 4 sur 4 boucles pilotées."))
        XCTAssertTrue(text.contains("  Boucles pilotées avec plus de 8 U d'insuline active : 4, dont 0 où le moteur propose un repas ou "
                                    + "signale une montée ; par issue :\n    - 4 × aucune proposition : verrou V4 seul\n"))
    }

    /// Le résumé regroupe les boucles sous V4 : V4 seul, V4 avec d'autres verrous, autres issues ; il compte celles où
    /// le moteur propose un repas ou signale une montée (la population que la piste 3 peut toucher).
    func testTrackSummaryGroupsLoopsUnderV4() {
        func step(_ minute: Int, piloted: Bool = true, iob: Double = 9, _ reason: ReplayReason, cause: String? = nil,
                  meal: Bool = false) -> ReplayStep {
            ReplayStep(date: at(15, minute), piloted: piloted, reason: reason, dose: nil, glucose: 200, insulinOnBoard: iob,
                       cause: cause, mealSignal: meal)
        }
        let steps = [step(0, .noProposal, cause: "verrous du moteur : V4", meal: true),
                     step(5, .noProposal, cause: "verrous du moteur : V2, V4"),
                     step(10, .quiet),
                     step(15, iob: 2, .noProposal, cause: "aucune correction demandée par le moteur"),
                     step(20, piloted: false, .notPiloted)]
        let run = ReplayRunResult(doses: [], steps: steps, episodes: [], loops: steps.count)
        let track = TrackMeasure(variant: .p3, result: run, simulated: SimulatedGlucose())
        let text = ReplayReport.tracks(base: run, tracks: [track], reliable: true)
        XCTAssertTrue(text.contains("dans le rejeu de base : 3 sur 4 boucles pilotées."))
        XCTAssertTrue(text.contains(["  Boucles pilotées avec plus de 8 U d'insuline active : 3, dont 1 où le moteur propose un repas ou "
                                     + "signale une montée ; par issue :",
                                     "    - 1 × aucune proposition : verrou V4 et d'autres verrous",
                                     "    - 1 × aucune proposition : verrou V4 seul",
                                     "    - 1 × silence après un envoi ou un geste de l'utilisateur", ""].joined(separator: "\n")))

        // Détail daté : les boucles sous V4 où le moteur voit un repas sont listées avec leur issue, même sans dose changée.
        let detail = ReplayReport.trackDetail(base: run, tracks: [track])
        XCTAssertTrue(detail.contains(["=== P3 épisode de repas ouvert sous V4", "Aucune dose changée.",
                                       "Boucles sous le verrou V4 où le moteur propose un repas ou signale une montée :",
                                       "  2026-12-15 15:00:00 aucune proposition : verrous du moteur : V4", ""].joined(separator: "\n")))
    }

    /// Écarts classés sans valeur : dose différente, puis la raison du rejeu à la boucle qui précède.
    func testGapsAreClassifiedByCause() {
        let steps = [ReplayStep(date: at(11), piloted: true, reason: .withheld, dose: nil, glucose: 200, insulinOnBoard: 1,
                                detail: "l'insuline active (8 U) couvre déjà la hausse.", cause: "insuline active suffisante (plancher de 110)")]
        let real = [RealDose(date: at(10), units: 0.5), RealDose(date: at(11).addingTimeInterval(5), units: 1)]
        let calculated = [ReplayDose(date: at(10), units: 0.6, kind: .correction), ReplayDose(date: at(15), units: 1, kind: .correction)]
        let gaps = ReplayReport.gaps(real: real, calculated: calculated, kind: .correction, steps: steps,
                                     actions: [action(at(15, 1), "blocked", reason: "Verrous : nuit")])
        XCTAssertEqual(gaps.map(\.side), [.missing, .extra, .missing, .extra])
        XCTAssertEqual(gaps.map(\.cause), ["dose différente au même moment", "dose différente au même moment",
                                           "le rejeu n'envoie pas : insuline active suffisante (plancher de 110)",
                                           "l'application a noté : blocked"])
        XCTAssertFalse(gaps.map(\.cause).joined().contains("8 U"), "une cause ne cite aucune valeur")
    }
}
