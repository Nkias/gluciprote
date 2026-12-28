import XCTest
@testable import LoopV4Kit

/// V106 lot Q : réglages figés, liste d'attente, un changement par semaine, retour arrière automatique.
/// Données fictives seulement.
final class SettingsFreezeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86400
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("freeze-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Mesures toutes les 5 min de `start` à `start + minutes` (compris), à la même valeur.
    private func samples(_ mgdl: Double, from start: Date, minutes: Int) -> [GlucosePoint] {
        stride(from: 0, through: minutes, by: 5).map { GlucosePoint(date: start.addingTimeInterval(Double($0) * 60), mgdl: mgdl) }
    }

    /// Une semaine de mesures toutes les 5 min : la part `inRange` à 120 mg/dL, le reste à 220 mg/dL.
    private func week(_ start: Date, inRange: Double) -> [GlucosePoint] {
        let count = 7 * 288
        return (0..<count).map { GlucosePoint(date: start.addingTimeInterval(Double($0) * 300),
                                              mgdl: Double($0) < inRange * Double(count) ? 120 : 220) }
    }

    /// Quatre semaines avant `date`, à 80 % dans la cible.
    private func fourWeeks(before date: Date, inRange: Double = 0.8) -> [GlucosePoint] {
        (1...4).flatMap { week(date.addingTimeInterval(-Double($0) * 7 * day), inRange: inRange) }
    }

    private func proposal(_ parameter: String = "preBolusShare", _ from: Double = 0.3, _ to: Double = 0.35,
                          at date: Date? = nil) -> SettingProposal {
        SettingProposal(date: date ?? t0, parameter: parameter, from: from, to: to, reason: "essai")
    }

    private func pilotURL(_ dir: URL) -> URL { dir.appendingPathComponent("algorithm-settings.json") }

    /// Ancienne adoption du bilan, écrite avant la V106 (fixture).
    @discardableResult
    private func oldAdoption(_ dir: URL, _ parameter: String, _ from: Double, _ to: Double, daysAgo: Double = 30) throws -> UUID {
        let pilot = AlgorithmSettingsStore(fileURL: pilotURL(dir))
        let record = try XCTUnwrap(pilot.apply(SettingChange(parameter: parameter, from: from, to: to, reason: "fixture"),
                                               origin: .claude, verdict: "ancienne adoption", ghostOnly: true,
                                               now: t0.addingTimeInterval(-daysAgo * day)))
        return record.id
    }

    /// Entrées fictives où la part du pré-bolus change des doses du fantôme (même jeu que `GhostTabTests`).
    private func mealInputs() -> [GhostInput] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        func at(_ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: h, minute: m))! }
        let meals = (1...40).map { MealRecord(date: at(12, 30).addingTimeInterval(-Double($0) * 86400), carbs: 50, moment: .lunch) }
        return stride(from: 0.0, through: 180, by: 15).map { minutes in
            let now = at(12, 15).addingTimeInterval(minutes * 60)
            let g: Double = minutes < 75 ? 200 : 150
            let past = stride(from: 180.0, through: 0, by: -5).map { GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: g) }
            let future = stride(from: 5.0, through: 360, by: 5).map { GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: g) }
            return GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 1,
                              loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                              bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: meals,
                              therapy: TherapyValues(sensitivity: 50, carbRatio: 5, target: 100, suspendThreshold: 70, maxBolus: 10),
                              realBolusUnits: 0, predictedInsulinOnly: future)
        }
    }

    // MARK: Gel

    func testDailyDebriefChangesNoSettingAndQueuesAProposal() throws {
        let dir = try temporaryDirectory()
        try oldAdoption(dir, "usualStartOffset.dinner", 0, 5)
        let pilotBytes = try Data(contentsOf: pilotURL(dir))
        let service = GhostDebriefService(directory: dir)
        let inputs = GhostInputStore(directory: dir)
        for input in mealInputs() { inputs.append(input) }
        let response = """
        Étude sur données fictives.
        ```json
        {"changes":[{"parameter":"preBolusShare","from":0.3,"to":0.4,"reason":"pic trop haut"},
                    {"parameter":"riseSlope","from":2,"to":2.5,"reason":"sans effet au rejeu"},
                    {"parameter":"maxPerDose","from":1,"to":2,"reason":"interdit"}]}
        ```
        """
        let now = t0.addingTimeInterval(day)
        let record = service.record(response: response, day: t0, timeZone: paris, source: .automatic, now: now)
        XCTAssertEqual(record.proposals.map(\.accepted), [false, false, false], "le bilan n'adopte rien")
        // Les refus automatiques du rejeu restent : seule la correction qu'il accepte entre en liste d'attente.
        XCTAssertEqual(record.proposals.map { $0.queued == true }, [true, false, false])
        XCTAssertEqual(try Data(contentsOf: pilotURL(dir)), pilotBytes, "réglages en service intacts")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("debrief-settings.json").path),
                       "l'ancien magasin d'essai n'est plus écrit")
        XCTAssertEqual(service.settings.current, .default)
        let pending = SettingsChangeCenter(directory: dir).pending
        XCTAssertEqual(pending.map(\.parameter), ["preBolusShare"])
        XCTAssertEqual(pending.first?.from, 0.3)
        XCTAssertEqual(pending.first?.to, 0.4)
        XCTAssertEqual(pending.first?.reason, "pic trop haut")
        XCTAssertEqual(pending.first?.date, now)
        XCTAssertTrue(SettingsChangeCenter(directory: dir).changes.isEmpty)
        XCTAssertEqual(GhostViewModel.recordedMessage(record),
                       "Réponse enregistrée : 1 proposition en liste d'attente sur 3. Aucun réglage n'a changé.")
    }

    func testDebriefWithoutDataQueuesNothing() throws {
        let dir = try temporaryDirectory()
        let response = """
        ```json
        {"changes":[{"parameter":"preBolusShare","from":0.3,"to":0.4,"reason":"sans rejeu possible"}]}
        ```
        """
        let record = GhostDebriefService(directory: dir).record(response: response, day: t0, timeZone: paris, source: .pasted, now: t0)
        XCTAssertEqual(record.proposals.map { $0.queued == true }, [false])
        XCTAssertTrue(SettingsChangeCenter(directory: dir).pending.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pilotURL(dir).path))
    }

    func testNewProposalReplacesThePendingOneOfTheSameSetting() throws {
        let dir = try temporaryDirectory()
        let center = SettingsChangeCenter(directory: dir)
        let first = proposal("preBolusShare", 0.3, 0.35)
        center.enqueue(first)
        center.enqueue(proposal("preBolusShare", 0.3, 0.4))
        center.enqueue(proposal("totalShare", 0.8, 0.7))
        XCTAssertEqual(center.pending.map(\.to), [0.4, 0.7])
        // L'ancienne reste dans le fichier, marquée remplacée : rien n'est effacé.
        XCTAssertEqual(center.proposals.first { $0.id == first.id }?.status, .replaced)
        center.dismiss(try XCTUnwrap(center.pending.first?.id))
        XCTAssertEqual(center.pending.map(\.parameter), ["totalShare"])
        XCTAssertEqual(center.proposals.count, 3)
    }

    /// Seul `SettingsChangeCenter` (décision, retour arrière) écrit les réglages en service : les deux fonctions
    /// d'écriture du magasin ne sont pas publiques et aucun autre fichier du moteur ne les appelle.
    func testOnlyTheChangeCenterWritesSettings() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/LoopV4Kit")
        let files = try FileManager.default.contentsOfDirectory(atPath: sources.path).filter { $0.hasSuffix(".swift") }
        XCTAssertGreaterThan(files.count, 20)
        for file in files {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(text.contains("func propose(") || text.contains(".propose(changes") || text.contains("settings.propose("),
                           "\(file) : l'adoption par le bilan n'existe plus")
            if file == "GhostDebrief.swift" {
                XCTAssertFalse(text.contains("public func rollback(to") || text.contains("public func apply("), file)
                XCTAssertTrue(text.contains("    func rollback(to version: Int") && text.contains("    func apply(_ change: SettingChange"))
            } else if file != "SettingsChangeCenter.swift" {
                XCTAssertFalse(text.contains(".rollback(to:") || text.contains("pilot.apply(") || text.contains("settings.apply("),
                               "\(file) ne doit pas écrire de réglage")
            }
        }
    }

    func testProposalHistoryHasNoDuplicate() throws {
        let dir = try temporaryDirectory()
        let service = GhostDebriefService(directory: dir)
        // Proposition de la R11 : enregistrée à la fois dans l'ancien magasin d'essai et dans le débrief.
        let old = SettingsVersionRecord(date: t0, origin: .claude, fromVersion: 1,
                                        changes: [SettingChange(parameter: "preBolusShare", from: 0.3, to: 0.4, reason: "fixture")],
                                        rejected: [], accepted: true, verdict: "fixture",
                                        settings: AlgorithmSettings(version: 2, preBolusShare: 0.4))
        let lab = AlgorithmSettingsStore.FileContent(current: old.settings, history: [old])
        try JSONEncoder().encode(lab).write(to: service.settings.fileURL)
        service.debriefs.append(DebriefRecord(day: "2027-01-15", createdAt: t0, source: .automatic, text: "fixture", proposals: [old]))
        XCTAssertEqual(service.proposalHistory.map(\.id), [old.id])
    }

    // MARK: Un changement par semaine

    func testWeeklyWindowIsSliding() {
        let changes = [t0]
        XCTAssertEqual(SettingsChangePolicy.nextAllowed(changes: changes, now: t0.addingTimeInterval(7 * day - 1)),
                       t0.addingTimeInterval(7 * day))
        XCTAssertNil(SettingsChangePolicy.nextAllowed(changes: changes, now: t0.addingTimeInterval(7 * day)))
        XCTAssertNil(SettingsChangePolicy.nextAllowed(changes: [], now: t0))
        XCTAssertNotNil(SettingsChangePolicy.nextAllowed(changes: changes, now: t0.addingTimeInterval(-day)),
                        "horloge reculée : la fenêtre reste fermée")
        XCTAssertEqual(SettingsChangePolicy.nextAllowed(changes: [t0, t0.addingTimeInterval(2 * day)],
                                                        now: t0.addingTimeInterval(8 * day)),
                       t0.addingTimeInterval(9 * day), "le dernier changement compte")
    }

    func testRefusals() {
        let s = AlgorithmSettings.default
        func refusal(_ p: SettingProposal, changes: [Date] = [], watching: Bool = false, now: Date? = nil) -> SettingsChangePolicy.Refusal? {
            SettingsChangePolicy.refusal(of: p, current: s, changes: changes, watching: watching, now: now ?? t0)
        }
        XCTAssertNil(refusal(proposal()))
        XCTAssertEqual(refusal(proposal("preBolusShare", 0.25, 0.3)), .obsolete)
        XCTAssertEqual(refusal(proposal("preBolusShare", 0.3, 0.3)), .obsolete, "aucun changement")
        XCTAssertEqual(refusal(proposal("preBolusShare", 0.3, 0.9)), .notAllowed)
        XCTAssertEqual(refusal(proposal("maxPerDose", 1, 2)), .notAllowed)
        XCTAssertEqual(refusal(proposal(), changes: [t0], now: t0.addingTimeInterval(day)),
                       .weeklyLimit(t0.addingTimeInterval(7 * day)))
        XCTAssertEqual(refusal(proposal(), changes: [t0], watching: true, now: t0.addingTimeInterval(7 * day)),
                       .watchInProgress)
        for r in [SettingsChangePolicy.Refusal.weeklyLimit(t0), .obsolete, .notAllowed, .unreadable, .watchInProgress] {
            XCTAssertTrue(r.message.hasSuffix("."), r.message)
        }
    }

    func testApplyKeepsOldValueAndDateAndBlocksASecondChange() throws {
        let dir = try temporaryDirectory()
        let center = SettingsChangeCenter(directory: dir)
        let first = proposal(), second = proposal("totalShare", 0.8, 0.7)
        center.enqueue(first)
        center.enqueue(second)
        XCTAssertNil(center.apply(first.id, history: [], now: t0).refusal)
        XCTAssertEqual(center.pilot.current.preBolusShare, 0.35)
        let change = try XCTUnwrap(center.changes.first)
        XCTAssertEqual(change.from, 0.3)
        XCTAssertEqual(change.to, 0.35)
        XCTAssertEqual(change.date, t0)
        XCTAssertEqual(change.status, .watching)
        XCTAssertEqual(change.fromVersion, 1)
        let record = try XCTUnwrap(center.pilot.history.last)
        XCTAssertEqual(record.id, change.id)
        XCTAssertEqual(record.date, t0)
        XCTAssertFalse(record.appliedToGhostOnly)
        XCTAssertEqual(center.pending.map(\.parameter), ["totalShare"])
        XCTAssertEqual(center.proposals.first { $0.id == first.id }?.status, .applied)
        XCTAssertEqual(center.apply(second.id, history: [], now: t0.addingTimeInterval(6 * day)).refusal,
                       .weeklyLimit(t0.addingTimeInterval(7 * day)))
        XCTAssertEqual(center.apply(first.id, history: [], now: t0.addingTimeInterval(8 * day)).refusal, .obsolete,
                       "une proposition déjà appliquée ne se rejoue pas")
        XCTAssertEqual(center.pilot.current.totalShare, 0.8)
        // La semaine reste prise même si la liste d'attente est perdue : l'historique des réglages fait foi.
        try FileManager.default.moveItem(at: dir.appendingPathComponent("settings-queue.json"),
                                         to: dir.appendingPathComponent("settings-queue-perdu.json"))
        let other = SettingsChangeCenter(directory: dir)
        other.enqueue(second)
        XCTAssertEqual(other.apply(second.id, history: [], now: t0.addingTimeInterval(day)).refusal,
                       .weeklyLimit(t0.addingTimeInterval(7 * day)))
        XCTAssertNil(other.apply(second.id, history: [], now: t0.addingTimeInterval(7 * day)).refusal)
        XCTAssertEqual(other.pilot.current.totalShare, 0.7)
    }

    func testApplyRefusedWhenSettingsFileIsUnreadable() throws {
        let dir = try temporaryDirectory()
        try Data("illisible".utf8).write(to: pilotURL(dir))
        let center = SettingsChangeCenter(directory: dir)
        let p = proposal()
        center.enqueue(p)
        XCTAssertEqual(center.apply(p.id, history: [], now: t0).refusal, .unreadable)
        XCTAssertEqual(try Data(contentsOf: pilotURL(dir)), Data("illisible".utf8))
        XCTAssertTrue(center.changes.isEmpty)
        XCTAssertEqual(center.pending.map(\.id), [p.id], "la proposition reste en attente")
        XCTAssertNotNil(center.overview(now: t0).unavailable)
    }

    func testApplyWaitsForTheDaySevenVerdict() throws {
        let center = SettingsChangeCenter(directory: try temporaryDirectory())
        let first = proposal(), second = proposal("totalShare", 0.8, 0.7)
        center.enqueue(first)
        center.enqueue(second)
        XCTAssertNil(center.apply(first.id, history: [], now: t0).refusal)
        let after = t0.addingTimeInterval(7 * day + 1)
        XCTAssertEqual(center.apply(second.id, history: [], now: after).refusal, .watchInProgress)
        XCTAssertEqual(center.pilot.current.totalShare, 0.8)
        // La mesure suivante rend le verdict du septième jour (ici : trop peu de mesures pour comparer).
        let notice = try XCTUnwrap(center.observe([], now: after))
        XCTAssertFalse(notice.urgent)
        XCTAssertEqual(center.changes.first?.status, .notEvaluable)
        XCTAssertNil(center.apply(second.id, history: [], now: after.addingTimeInterval(60)).refusal)
    }

    // MARK: Retour arrière : déclencheurs

    private func verdict(_ s: [GlucosePoint], baseline: Double? = nil, after: TimeInterval = 86400) -> SettingsRollbackPolicy.Verdict {
        SettingsRollbackPolicy.evaluate(changeDate: t0, samples: s, baselineTIR: baseline, now: t0.addingTimeInterval(after))
    }

    func testFifteenMinutesUnder54TriggersAtOnce() {
        XCTAssertEqual(verdict(samples(50, from: t0.addingTimeInterval(600), minutes: 10)), .watching)
        XCTAssertEqual(verdict(samples(50, from: t0.addingTimeInterval(600), minutes: 15)), .rollback(.severeLow))
        XCTAssertEqual(verdict(samples(54, from: t0.addingTimeInterval(600), minutes: 60)), .watching, "sous 54 strictement")
        XCTAssertEqual(verdict(samples(50, from: t0.addingTimeInterval(-3600), minutes: 30)), .watching, "avant le changement")
        // Deux mesures basses séparées par un trou ne font pas 15 minutes continues.
        XCTAssertEqual(verdict([GlucosePoint(date: t0.addingTimeInterval(600), mgdl: 50),
                                GlucosePoint(date: t0.addingTimeInterval(3000), mgdl: 50)]), .watching)
        // Une remontée au milieu interrompt le passage.
        XCTAssertEqual(verdict(samples(50, from: t0.addingTimeInterval(600), minutes: 5)
                               + [GlucosePoint(date: t0.addingTimeInterval(1200), mgdl: 60)]
                               + samples(50, from: t0.addingTimeInterval(1500), minutes: 5)), .watching)
        // Mesures du capteur décalées de quelques secondes : toujours 15 minutes.
        let jitter = [0.0, 302, 598, 899].map { GlucosePoint(date: t0.addingTimeInterval(600 + $0), mgdl: 50) }
        XCTAssertEqual(verdict(jitter), .rollback(.severeLow))
        // Une valeur non finie est ignorée.
        XCTAssertEqual(verdict([GlucosePoint(date: t0.addingTimeInterval(600), mgdl: .nan)]), .watching)
    }

    func testThirdEpisodeUnder70In7DaysTriggers() {
        func episode(_ hours: Double) -> [GlucosePoint] {
            samples(65, from: t0.addingTimeInterval(hours * 3600), minutes: 15)
                + samples(100, from: t0.addingTimeInterval(hours * 3600 + 1200), minutes: 30)
        }
        XCTAssertEqual(verdict(episode(1) + episode(30)), .watching)
        XCTAssertEqual(verdict(episode(1) + episode(30) + episode(60), after: 3 * day), .rollback(.repeatedLows))
        // Le troisième est sous 70 depuis moins de 15 minutes : pas encore un épisode.
        XCTAssertEqual(verdict(episode(1) + episode(30) + samples(65, from: t0.addingTimeInterval(60 * 3600), minutes: 10),
                               after: 3 * day), .watching)
        // Un épisode d'avant le changement ou d'après les 7 jours ne compte pas.
        XCTAssertEqual(verdict(episode(-5) + episode(1) + episode(30), after: 3 * day), .watching)
        XCTAssertEqual(verdict(episode(1) + episode(30) + episode(7 * 24 + 1), after: 8 * day), .notEvaluable)
    }

    func testBriefRecoveryDoesNotSplitAnEpisode() {
        var s: [GlucosePoint] = []
        for k in 0..<3 {
            let start = t0.addingTimeInterval(3600 + Double(k) * 25 * 60)
            s += samples(65, from: start, minutes: 15) + samples(72, from: start.addingTimeInterval(20 * 60), minutes: 0)
        }
        XCTAssertEqual(SettingsRollbackPolicy.episodes(below: 70, in: s).count, 1)
        // Quinze minutes au-dessus du seuil ferment l'épisode : le suivant compte à part.
        let two = samples(65, from: t0, minutes: 15) + samples(90, from: t0.addingTimeInterval(1200), minutes: 15)
            + samples(65, from: t0.addingTimeInterval(2400), minutes: 15)
        XCTAssertEqual(SettingsRollbackPolicy.episodes(below: 70, in: two), [t0, t0.addingTimeInterval(2400)])
    }

    func testDaySevenComparesTimeInRangeWithTheFourWeeksBefore() throws {
        let before = [0.6, 0.8, 0.8, 0.9].enumerated().flatMap { k, r in
            week(t0.addingTimeInterval(-Double(4 - k) * 7 * day), inRange: r)
        }
        let baseline = SettingsRollbackPolicy.baselineTIR(samples: before, before: t0)
        XCTAssertEqual(try XCTUnwrap(baseline), 0.8, accuracy: 0.001)
        XCTAssertEqual(verdict(week(t0, inRange: 0.69), baseline: baseline, after: 7 * day), .rollback(.timeInRangeDrop))
        XCTAssertEqual(verdict(week(t0, inRange: 0.71), baseline: baseline, after: 7 * day), .kept)
        XCTAssertEqual(verdict(week(t0, inRange: 0.2), baseline: baseline, after: 6 * day), .watching, "jamais avant le jour 7")
        XCTAssertEqual(verdict(samples(220, from: t0, minutes: 600), baseline: baseline, after: 7 * day), .notEvaluable)
        XCTAssertEqual(verdict(week(t0, inRange: 0.2), baseline: nil, after: 7 * day), .notEvaluable)
        XCTAssertNil(SettingsRollbackPolicy.baselineTIR(samples: week(t0.addingTimeInterval(-7 * day), inRange: 1), before: t0),
                     "moins de deux semaines connues")
        // Trois semaines connues : la médiane est celle du milieu.
        let three = [0.5, 0.7, 0.9].enumerated().flatMap { k, r in week(t0.addingTimeInterval(-Double(3 - k) * 7 * day), inRange: r) }
        XCTAssertEqual(try XCTUnwrap(SettingsRollbackPolicy.baselineTIR(samples: three, before: t0)), 0.7, accuracy: 0.001)
    }

    // MARK: Retour arrière : jamais plus d'insuline après une hypo

    func testEverySettingHasAnInsulinDirection() {
        let more = ["preBolusShare", "totalShare", "preBolusLead", "carbPercentile"]
        for name in AlgorithmSettings.parameterNames {
            XCTAssertEqual(SettingsRollbackPolicy.insulinDirection(name), more.contains(name) ? 1 : -1, name)
        }
        XCTAssertEqual(AlgorithmSettings.parameterNames.count, 12)
    }

    func testHypoRollbackNeverRaisesInsulin() {
        let lowering: [(String, Double, Double)] = [  // réglage, valeur précédente, valeur changée (moins d'insuline)
            ("totalShare", 0.8, 0.7), ("preBolusShare", 0.35, 0.3), ("preBolusLead", 20, 15), ("carbPercentile", 0.4, 0.3),
            ("riseSlope", 1.8, 2), ("riseSlopeInWindow", 1.2, 1.5),
        ]
        for (p, from, to) in lowering {
            XCTAssertEqual(SettingsRollbackPolicy.target(parameter: p, previous: from, current: to, afterHypo: true), to, p)
            XCTAssertEqual(SettingsRollbackPolicy.target(parameter: p, previous: from, current: to, afterHypo: false), from, p)
            // Sens inverse : le changement donnait plus d'insuline, on revient.
            XCTAssertEqual(SettingsRollbackPolicy.target(parameter: p, previous: to, current: from, afterHypo: true), to, p)
        }
        // Relecture, constat 01 : déplacer une heure habituelle fait entrer ou sortir une montée de la
        // fenêtre du repas, sans sens constant. Après une hypo, la valeur en service reste, dans les deux sens.
        for (from, to) in [(-15.0, 0.0), (0.0, -15.0)] {
            let p = "usualStartOffset.lunch"
            XCTAssertEqual(SettingsRollbackPolicy.target(parameter: p, previous: from, current: to, afterHypo: true), to)
            XCTAssertEqual(SettingsRollbackPolicy.target(parameter: p, previous: from, current: to, afterHypo: false), from)
        }
    }

    // MARK: Exécution

    private func applied(_ p: SettingProposal, directory: URL, history: [GlucosePoint] = []) throws -> SettingsChangeCenter {
        let center = SettingsChangeCenter(directory: directory)
        center.enqueue(p)
        XCTAssertNil(center.apply(p.id, history: history, now: t0).refusal)
        return center
    }

    func testSevereLowRestoresPreviousValueOnceAndSaysWhat() throws {
        let dir = try temporaryDirectory()
        let center = try applied(proposal(), directory: dir)
        XCTAssertTrue(center.isWatching)
        XCTAssertNil(center.observe(samples(100, from: t0, minutes: 30), now: t0.addingTimeInterval(1800)))
        // Les mesures arrivent au fil de l'eau : le fichier de surveillance les garde.
        XCTAssertNil(center.observe(samples(50, from: t0.addingTimeInterval(2100), minutes: 5), now: t0.addingTimeInterval(2400)))
        let notice = try XCTUnwrap(SettingsChangeCenter(directory: dir).observe(
            samples(50, from: t0.addingTimeInterval(2700), minutes: 5), now: t0.addingTimeInterval(3000)))
        XCTAssertTrue(notice.urgent)
        XCTAssertEqual(notice.title, "Réglage rétabli")
        XCTAssertTrue(notice.body.contains("Part du pré-bolus"), notice.body)   // quoi
        XCTAssertTrue(notice.body.contains("54 mg/dL"), notice.body)            // pourquoi
        XCTAssertTrue(notice.body.contains("30 %"), notice.body)                // valeur rétablie
        XCTAssertTrue(notice.body.contains("35 %"), notice.body)
        XCTAssertEqual(center.pilot.current.preBolusShare, 0.3)
        XCTAssertEqual(center.pilot.current.version, 3)
        let record = try XCTUnwrap(center.pilot.history.last)
        XCTAssertEqual(record.origin, .rollback)
        XCTAssertEqual(record.rollbackTarget, 1, "le retour passe par AlgorithmSettingsStore.rollback(to:)")
        XCTAssertEqual(record.verdict, "retour arrière automatique")
        XCTAssertEqual(center.changes.first?.status, .rolledBack)
        XCTAssertEqual(center.changes.first?.endedAt, t0.addingTimeInterval(3000))
        XCTAssertFalse(center.isWatching)
        XCTAssertNil(center.observe(samples(40, from: t0.addingTimeInterval(3600), minutes: 30), now: t0.addingTimeInterval(5400)))
        XCTAssertEqual(center.pilot.current.version, 3, "un seul retour")
        // Un changement annulé ne se refait pas d'un geste.
        XCTAssertFalse(center.overview(now: t0.addingTimeInterval(8 * day)).history.contains { $0.canRollBack })
    }

    func testHypoAfterAChangeThatLoweredInsulinKeepsTheCautiousValue() throws {
        let center = try applied(proposal("totalShare", 0.8, 0.7), directory: try temporaryDirectory())
        let notice = try XCTUnwrap(center.observe(samples(50, from: t0, minutes: 20), now: t0.addingTimeInterval(1200)))
        XCTAssertEqual(center.pilot.current.totalShare, 0.7)
        XCTAssertEqual(center.pilot.current.version, 2, "rien n'est écrit")
        XCTAssertEqual(center.changes.first?.status, .heldCautious)
        XCTAssertTrue(notice.urgent)
        XCTAssertTrue(notice.body.contains("plus d'insuline"), notice.body)
        XCTAssertTrue(notice.body.contains("80 %") && notice.body.contains("70 %"), notice.body)
        XCTAssertFalse(center.isWatching)
    }

    func testThreeLowEpisodesRestoreAValueThatGaveMoreInsulin() throws {
        let center = try applied(proposal("riseSlope", 2, 1.5), directory: try temporaryDirectory())
        var notice: SettingsNotice?
        for k in 0..<3 {
            let start = t0.addingTimeInterval(Double(k + 1) * 20 * 3600)
            notice = center.observe(samples(66, from: start, minutes: 15) + samples(110, from: start.addingTimeInterval(1200), minutes: 20),
                                    now: start.addingTimeInterval(2400))
            if k < 2 { XCTAssertNil(notice) }
        }
        XCTAssertEqual(center.pilot.current.riseSlope, 2)
        XCTAssertTrue(try XCTUnwrap(notice).body.contains("trois fois sous 70 mg/dL"))
    }

    func testAutomaticRollbackTouchesOnlyTheWatchedSetting() throws {
        let dir = try temporaryDirectory()
        try oldAdoption(dir, "totalShare", 0.8, 0.7)
        let center = try applied(proposal(), directory: dir)
        // Un autre réglage a changé entre-temps (fichier modifié hors du protocole) : il n'est pas touché.
        XCTAssertNotNil(center.pilot.apply(SettingChange(parameter: "carbPercentile", from: 0.25, to: 0.3, reason: "fixture"),
                                           origin: .claude, verdict: "fixture", now: t0.addingTimeInterval(60)))
        let notice = center.observe(samples(50, from: t0.addingTimeInterval(120), minutes: 20), now: t0.addingTimeInterval(1400))
        XCTAssertNotNil(notice)
        XCTAssertEqual(center.pilot.current.preBolusShare, 0.3)
        XCTAssertEqual(center.pilot.current.totalShare, 0.7, "l'ancienne adoption reste")
        XCTAssertEqual(center.pilot.current.carbPercentile, 0.3)
        XCTAssertEqual(center.pilot.history.last?.changes.map(\.parameter), ["preBolusShare"])
    }

    func testDaySevenDropRestoresThePreviousValue() throws {
        let dir = try temporaryDirectory()
        // Le changement a baissé l'insuline et la semaine n'a aucune hypo : la valeur précédente revient.
        let center = try applied(proposal("totalShare", 0.8, 0.7), directory: dir, history: fourWeeks(before: t0))
        XCTAssertEqual(try XCTUnwrap(center.changes.first?.baselineTIR), 0.8, accuracy: 0.001)
        XCTAssertNil(center.observe(week(t0, inRange: 0.6), now: t0.addingTimeInterval(7 * day - 60)))
        let notice = try XCTUnwrap(center.observe([], now: t0.addingTimeInterval(7 * day)))
        XCTAssertTrue(notice.urgent)
        XCTAssertTrue(notice.body.contains("10 points"), notice.body)
        XCTAssertTrue(notice.body.contains("80 %"), notice.body)
        XCTAssertEqual(center.pilot.current.totalShare, 0.8)
        XCTAssertEqual(center.changes.first?.status, .rolledBack)
    }

    func testHypoAfterAnUsualTimeChangeLeavesTheValueInService() throws {
        // Déjeuner avancé de 15 minutes, puis hypo : revenir à l'heure d'avant pourrait déclencher une proposition.
        let center = try applied(proposal("usualStartOffset.lunch", 0, -15), directory: try temporaryDirectory())
        let notice = try XCTUnwrap(center.observe(samples(50, from: t0, minutes: 20), now: t0.addingTimeInterval(1200)))
        XCTAssertEqual(center.pilot.current.usualStartOffset(.lunch), -15)
        XCTAssertEqual(center.pilot.current.version, 2, "rien n'est écrit")
        XCTAssertEqual(center.changes.first?.status, .heldCautious)
        XCTAssertTrue(notice.urgent)
        XCTAssertFalse(notice.body.contains("donnerait plus d'insuline"), notice.body)
        XCTAssertTrue(notice.body.contains("rien ne prouve"), notice.body)
        XCTAssertFalse(center.isWatching)
    }

    func testDaySevenDropWithALowDuringTheWeekNeverRaisesInsulin() throws {
        let center = try applied(proposal("totalShare", 0.8, 0.7), directory: try temporaryDirectory(),
                                 history: fourWeeks(before: t0))
        var watched = week(t0, inRange: 0.6)
        for i in 100...103 { watched[i].mgdl = 65 }   // un épisode de 15 minutes sous 70
        let notice = try XCTUnwrap(center.observe(watched, now: t0.addingTimeInterval(7 * day)))
        XCTAssertEqual(center.pilot.current.totalShare, 0.7)
        XCTAssertEqual(center.changes.first?.status, .heldCautious)
        XCTAssertTrue(notice.body.contains("plus d'insuline"), notice.body)
    }

    func testDaySevenKeepsAGoodChangeWithoutMessage() throws {
        let center = try applied(proposal(), directory: try temporaryDirectory(), history: fourWeeks(before: t0))
        XCTAssertNil(center.observe(week(t0, inRange: 0.85), now: t0.addingTimeInterval(7 * day)))
        XCTAssertEqual(center.changes.first?.status, .kept)
        XCTAssertEqual(center.pilot.current.preBolusShare, 0.35)
        XCTAssertFalse(center.isWatching)
    }

    func testWatchRunsAtMostOncePerMinute() throws {
        let center = SettingsChangeCenter(directory: try temporaryDirectory())
        XCTAssertNil(center.watchStart(now: t0.addingTimeInterval(-600)), "rien à surveiller")
        let p = proposal()
        center.enqueue(p)
        XCTAssertNil(center.apply(p.id, history: [], now: t0).refusal)
        XCTAssertEqual(center.watchStart(now: t0.addingTimeInterval(300)), t0, "depuis le changement")
        XCTAssertNil(center.watchStart(now: t0.addingTimeInterval(359)), "moins d'une minute après")
        XCTAssertEqual(center.watchStart(now: t0.addingTimeInterval(360)), t0)
        // Plus tard : seulement les dernières 24 heures, le reste est déjà dans le fichier de surveillance.
        XCTAssertEqual(center.watchStart(now: t0.addingTimeInterval(3 * day)), t0.addingTimeInterval(2 * day))
        // Horloge reculée : la surveillance n'est pas bloquée.
        XCTAssertNotNil(center.watchStart(now: t0.addingTimeInterval(2 * day)))
    }

    func testChangeWrittenWithoutItsSettingIsDropped() throws {
        let dir = try temporaryDirectory()
        let center = SettingsChangeCenter(directory: dir)
        let p = proposal()
        center.enqueue(p)
        XCTAssertNil(center.apply(p.id, history: [], now: t0).refusal)
        // Arrêt de l'app entre les deux écritures : la surveillance existe, le réglage n'a jamais été écrit.
        try FileManager.default.moveItem(at: pilotURL(dir), to: dir.appendingPathComponent("algorithm-settings-perdu.json"))
        XCTAssertNil(center.observe(samples(50, from: t0, minutes: 30), now: t0.addingTimeInterval(1800)))
        XCTAssertTrue(center.changes.isEmpty)
        XCTAssertEqual(center.pending.map(\.id), [p.id], "la proposition redevient en attente")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pilotURL(dir).path))
        XCTAssertNil(center.apply(p.id, history: [], now: t0.addingTimeInterval(3600)).refusal, "la semaine n'est pas prise")
    }

    // MARK: Retour arrière manuel et vue d'ensemble

    func testManualRollbackOfTheWatchedChangeIsImmediate() throws {
        let center = try applied(proposal(), directory: try temporaryDirectory())
        let id = try XCTUnwrap(center.pilot.history.last?.id)
        let entry = try XCTUnwrap(center.overview(now: t0.addingTimeInterval(60)).history.first)
        XCTAssertTrue(entry.canRollBack)
        XCTAssertTrue(entry.rollbackText.contains("30 %"), entry.rollbackText)
        XCTAssertNil(center.rollbackManually(id, now: t0.addingTimeInterval(60)).refusal)
        XCTAssertEqual(center.pilot.current.preBolusShare, 0.3)
        XCTAssertEqual(center.pilot.history.last?.verdict, "retour arrière demandé")
        XCTAssertEqual(center.changes.first?.status, .rolledBack)
        XCTAssertFalse(center.isWatching)
        XCTAssertEqual(center.rollbackManually(id, now: t0.addingTimeInterval(120)).refusal, .obsolete)
        XCTAssertFalse(center.overview(now: t0.addingTimeInterval(120)).history.contains { $0.canRollBack })
        // La semaine reste prise par la décision annulée.
        let other = proposal("totalShare", 0.8, 0.7)
        center.enqueue(other)
        XCTAssertEqual(center.apply(other.id, history: [], now: t0.addingTimeInterval(day)).refusal,
                       .weeklyLimit(t0.addingTimeInterval(7 * day)))
    }

    func testManualRollbackOfAnOldAdoptionIsTheChangeOfTheWeek() throws {
        let dir = try temporaryDirectory()
        let oldID = try oldAdoption(dir, "totalShare", 0.8, 0.7)
        let center = SettingsChangeCenter(directory: dir)
        let entry = try XCTUnwrap(center.overview(now: t0).history.first)
        XCTAssertEqual(entry.id, oldID)
        XCTAssertTrue(entry.status.contains("ancien bilan"), entry.status)
        XCTAssertTrue(entry.canRollBack)
        XCTAssertTrue(entry.rollbackText.contains("plus d'insuline"), entry.rollbackText)
        XCTAssertNil(center.rollbackManually(oldID, history: [], now: t0).refusal)
        XCTAssertEqual(center.pilot.current.totalShare, 0.8)
        XCTAssertTrue(center.isWatching, "le retour demandé est surveillé comme tout changement")
        let change = try XCTUnwrap(center.changes.first)
        XCTAssertEqual([change.from, change.to], [0.7, 0.8])
        // C'est le changement de la semaine.
        let p = proposal()
        center.enqueue(p)
        XCTAssertEqual(center.apply(p.id, history: [], now: t0.addingTimeInterval(day)).refusal,
                       .weeklyLimit(t0.addingTimeInterval(7 * day)))
        // Ce retour a remonté l'insuline : une hypo le défait.
        XCTAssertNotNil(center.observe(samples(50, from: t0.addingTimeInterval(3600), minutes: 15), now: t0.addingTimeInterval(4600)))
        XCTAssertEqual(center.pilot.current.totalShare, 0.7)
    }

    func testManualRollbackOfAnOldAdoptionWaitsForTheWeeklyWindow() throws {
        let dir = try temporaryDirectory()
        let oldID = try oldAdoption(dir, "totalShare", 0.8, 0.7)
        let center = try applied(proposal(), directory: dir)
        XCTAssertFalse(try XCTUnwrap(center.overview(now: t0.addingTimeInterval(day)).history.first { $0.id == oldID }).canRollBack)
        XCTAssertEqual(center.rollbackManually(oldID, now: t0.addingTimeInterval(day)).refusal,
                       .weeklyLimit(t0.addingTimeInterval(7 * day)))
        XCTAssertEqual(center.pilot.current.totalShare, 0.7)
    }

    func testOverviewListsEverySettingWithValueAndDate() throws {
        let dir = try temporaryDirectory()
        try oldAdoption(dir, "carbPercentile", 0.25, 0.3)
        let center = try applied(proposal(), directory: dir)
        center.enqueue(proposal("totalShare", 0.8, 0.7))
        let o = center.overview(now: t0.addingTimeInterval(day))
        XCTAssertEqual(o.settings.map(\.id), AlgorithmSettings.parameterNames)
        let share = try XCTUnwrap(o.settings.first { $0.id == "preBolusShare" })
        XCTAssertEqual(share.label, "Part du pré-bolus")
        XCTAssertEqual(share.value, "35 %")
        XCTAssertEqual(share.changed, t0)
        XCTAssertEqual(o.settings.first { $0.id == "carbPercentile" }?.changed, t0.addingTimeInterval(-30 * day))
        XCTAssertNil(try XCTUnwrap(o.settings.first { $0.id == "totalShare" }).changed, "valeur d'origine")
        XCTAssertEqual(o.proposals.map(\.to), ["70 %"])
        XCTAssertEqual(o.proposals.first?.reason, "essai")
        XCTAssertTrue(try XCTUnwrap(o.proposals.first).note.contains("moins d'insuline"))
        XCTAssertEqual(o.nextAllowed, t0.addingTimeInterval(7 * day))
        XCTAssertNil(o.unavailable)
        XCTAssertEqual(o.history.count, 2)
        XCTAssertTrue(try XCTUnwrap(o.history.first).status.contains("surveillance"), o.history.first?.status ?? "")
        XCTAssertEqual(o.history.map(\.canRollBack), [true, false], "seul le changement surveillé peut revenir cette semaine")
        XCTAssertEqual(center.overview(now: t0.addingTimeInterval(8 * day)).nextAllowed, nil)
    }
}
