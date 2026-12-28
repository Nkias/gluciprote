import XCTest
@testable import LoopV4Kit

/// Phase H (05/12/2026) : un détecteur choisi pour la décision ne remplace que la confirmation de la montée. Il ne
/// peut dépasser AUCUN plafond (2 U par dose, 6 U/h, 80 % du bolus estimé, garantie sans repas) ni passer un verrou.
final class MealDetectorPilotTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!

    private func at(_ h: Int, _ m: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: h, minute: m))!
    }

    private let lunch = MealHabit(moment: .lunch, dayKind: .workday, usualStart: DateComponents(hour: 12, minute: 30),
                                  estimatedCarbs: 50, usualRise: 60, knownMeals: 40, insufficientHistory: false)

    private func input(_ now: Date, rise: Bool?, curve: (Double) -> Double = { _ in 150 },
                       predictedMin: Double = 400) -> GhostInput {
        let past = stride(from: 180.0, through: 0, by: -5).map {
            GlucosePoint(date: now.addingTimeInterval(-$0 * 60), mgdl: curve($0))
        }
        let future = stride(from: 5.0, through: 360, by: 5).map {
            GlucosePoint(date: now.addingTimeInterval($0 * 60), mgdl: predictedMin)
        }
        return GhostInput(date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: 1,
                          loopCorrectionUnits: 0, sensorReliable: true, pumpReachable: true, reservoir: 100,
                          bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: [],
                          therapy: TherapyValues(sensitivity: 20, carbRatio: 5, target: 100, suspendThreshold: 70, maxBolus: 10),
                          realBolusUnits: 0, predictedInsulinOnly: future, mealDetectorRise: rise)
    }

    func testDetectorCannotExceedCaps() {
        // Le détecteur annonce un repas à chaque pas pendant 2 h : doses ≤ 2 U, ≤ 6 U/h, total ≤ 80 % de 10 U.
        var episode: MealEpisode?
        var doses: [(date: Date, units: Double)] = []
        // Montée régulière de 0,6 mg/dL/min depuis 12 h 30 (ni arrêtée, ni trop forte) : les anomalies ne coupent pas.
        for k in 0..<24 {
            let now = at(12, 45).addingTimeInterval(Double(k) * 300)
            let since = now.timeIntervalSince(at(12, 30)) / 60
            let curve: (Double) -> Double = { 130 + 0.6 * max(0, since - $0) }
            let r = MealPlanner.step(input: input(now, rise: true, curve: curve), habits: [lunch], state: episode,
                                     previousMealDoses: doses, unforecastDoses: doses.reduce(0) { $0 + $1.units },
                                     requireFullHistory: true)
            XCTAssertLessThanOrEqual(r.dose, MealPlanner.maxPerDose + 1e-9)
            if r.dose > 0 { doses.append((now, r.dose)) }
            episode = r.episode
            let hour = doses.filter { $0.date > now.addingTimeInterval(-3600) }.reduce(0) { $0 + $1.units }
            XCTAssertLessThanOrEqual(hour, MealPlanner.maxPerHour + 1e-9)
        }
        XCTAssertGreaterThan(doses.count, 0)
        XCTAssertLessThanOrEqual(doses.reduce(0) { $0 + $1.units }, 0.8 * 10 + 1e-9)
    }

    func testDetectorRespectsNoMealGuarantee() {
        // Prévision « insuline seule » à 110 : la garantie sans repas (100 sur 4 h) limite à 0,5 U.
        let r = MealPlanner.step(input: input(at(12, 40), rise: true, predictedMin: 110), habits: [lunch], state: nil,
                                 previousMealDoses: [], unforecastDoses: 0, requireFullHistory: true)
        XCTAssertLessThanOrEqual(r.dose, 0.5 + 1e-9)
    }

    func testOutsideUsualTimeOnlyAlerts() {
        let r = MealPlanner.step(input: input(at(16, 0), rise: true), habits: [lunch], state: nil,
                                 previousMealDoses: [], unforecastDoses: 0, requireFullHistory: true)
        XCTAssertEqual(r.dose, 0)
        XCTAssertEqual(r.alert, .unusualTime)
    }

    func testNightLockStillBlocks() {
        let r = MealPlanner.step(input: input(at(2, 0), rise: true), habits: [lunch], state: nil,
                                 previousMealDoses: [], unforecastDoses: 0, requireFullHistory: true)
        XCTAssertEqual(r.dose, 0)
        XCTAssertNil(r.episode)
    }

    func testFallingGlucoseStillBlocks() {
        // Glycémie en baisse : aucune dose même si le détecteur annonce un repas.
        let r = MealPlanner.step(input: input(at(12, 40), rise: true, curve: { 150 + $0 / 2 }), habits: [lunch],
                                 state: nil, previousMealDoses: [], unforecastDoses: 0, requireFullHistory: true)
        XCTAssertEqual(r.dose, 0)
    }

    func testDetectorSaysNoMealOverridesSlope() {
        // Montée de 2 mg/dL/min dans la fenêtre, mais le détecteur choisi ne voit pas de repas : rien.
        let steep = input(at(12, 45), rise: false, curve: { $0 >= 15 ? 130 : 130 + 2 * (15 - $0) })
        let r = MealPlanner.step(input: steep, habits: [lunch], state: nil, previousMealDoses: [],
                                 unforecastDoses: 0, requireFullHistory: true)
        XCTAssertNil(r.episode)
        // Sans détecteur choisi (nil) : la détection actuelle confirme la montée, comme avant.
        let reference = MealPlanner.step(input: input(at(12, 45), rise: nil, curve: { $0 >= 15 ? 130 : 130 + 2 * (15 - $0) }),
                                         habits: [lunch], state: nil, previousMealDoses: [], unforecastDoses: 0,
                                         requireFullHistory: true)
        XCTAssertNotNil(reference.episode?.riseConfirmedAt)
    }

    func testChoiceStoreDefaultsToReferenceAndRemembersPrevious() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("choice-\(UUID().uuidString).json")
        let store = MealDetectorChoiceStore(fileURL: url)
        XCTAssertEqual(store.choice, .reference)
        try store.set(.cusumHabits)
        XCTAssertEqual(store.choice, .cusumHabits)
        XCTAssertEqual(store.previous, .reference)
        try Data("illisible".utf8).write(to: url)
        XCTAssertEqual(store.choice, .reference, "fichier illisible : la référence")
    }

    func testOldGhostInputsDecodeWithoutDetector() throws {
        let i = input(at(12, 40), rise: nil)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(i)) as! [String: Any]
        json.removeValue(forKey: "mealDetectorRise")
        let decoded = try JSONDecoder().decode(GhostInput.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.mealDetectorRise)
    }
}

/// Observation en production : état gardé d'une boucle à l'autre, détections journalisées, conditions de passage.
final class MealDetectorObserverTests: XCTestCase {
    func testObserverPersistsStateAndReadiness() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("observer-\(UUID().uuidString)")
        let tz = TimeZone(identifier: "Europe/Paris")!
        let therapy = TherapyValues(sensitivity: 30, carbRatio: 12, target: 110, suspendThreshold: 70, maxBolus: 10)
        let t0 = Date(timeIntervalSinceReferenceDate: 818_294_400)
        let glucose = stride(from: 0.0, through: 480, by: 5).map { m in
            GlucosePoint(date: t0.addingTimeInterval(m * 60),
                         mgdl: 120 + 2.5 * 70 * KalmanCusumTests.absorbed(m - 240, tau: 45))
        }
        let meal = EnteredMeal(date: t0.addingTimeInterval(240 * 60), carbs: 70, moment: .lunch)
        var observer = MealDetectorObserver(directory: dir)
        for (i, p) in glucose.enumerated() {
            if i == 40 { observer = MealDetectorObserver(directory: dir) }   // relance de l'app : état relu
            observer.step(MealDetectorInput(date: p.date, timeZone: tz, glucose: Array(glucose[..<(i + 1)]), insulin: [],
                                            meals: p.date >= meal.date ? [meal] : [], habits: [], therapy: therapy))
        }
        let cusum = observer.detections.filter { $0.detector == MealDetectorChoice.cusumBase.rawValue }
        XCTAssertEqual(cusum.count, 1)
        let readiness = observer.readiness(for: MealDetectorChoice.cusumBase.rawValue, now: glucose.last!.date)
        XCTAssertEqual(readiness.evaluatedMeals, 1)
        XCTAssertFalse(readiness.isMet, "moins de 14 jours et de 30 repas : conditions non remplies")
        XCTAssertEqual(readiness.hyposAfterDetection, 0)
    }

    /// Relecture, constat 07 : un calibrage posé pendant que l'application tourne remplace les
    /// paramètres en mémoire, et une détection calculée avec les anciens paramètres n'est plus servie au moteur.
    func testCalibrationDroppedWhileRunningReplacesTheParametersInMemory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("observer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("meal-detector-settings.json")
        let tz = TimeZone(identifier: "Europe/Paris")!
        let therapy = TherapyValues(sensitivity: 30, carbRatio: 12, target: 110, suspendThreshold: 70, maxBolus: 10)
        let t0 = Date(timeIntervalSinceReferenceDate: 818_294_400)
        let glucose = stride(from: 0.0, through: 480, by: 5).map { m in
            GlucosePoint(date: t0.addingTimeInterval(m * 60),
                         mgdl: 120 + 2.5 * 70 * KalmanCusumTests.absorbed(m - 240, tau: 45))
        }
        func step(_ observer: MealDetectorObserver, _ i: Int) {
            observer.step(MealDetectorInput(date: glucose[i].date, timeZone: tz, glucose: Array(glucose[...i]), insulin: [],
                                            meals: [], habits: [], therapy: therapy))
        }
        let cusum = MealDetectorChoice.cusumBase.rawValue
        let observer = MealDetectorObserver(directory: dir)
        var detected: Int?
        for i in glucose.indices.dropLast() {
            step(observer, i)
            if observer.recentDetection(by: cusum, now: glucose[i].date) != nil { detected = i; break }
        }
        let k = try XCTUnwrap(detected, "le repas fictif doit être détecté avec les paramètres par défaut")
        XCTAssertEqual(observer.observationSettings?.base, MealDetectorSettings.default.base)

        var base = KalmanCusumSettings()
        base.tauCarbs = 60
        let calibrated = MealDetectorSettings(version: 2, base: base, validated: true, calibratedAt: t0)
        try calibrated.save(to: file)
        step(observer, k + 1)
        XCTAssertEqual(observer.observationSettings?.base, calibrated.base, "les détecteurs tournent avec le fichier posé")
        XCTAssertNil(observer.recentDetection(by: cusum, now: glucose[k + 1].date),
                     "une détection des anciens paramètres ne confirme plus la montée")

        // Un fichier devenu illisible ne fait pas revenir aux paramètres par défaut.
        try Data("illisible".utf8).write(to: file)
        step(observer, k + 2)
        XCTAssertEqual(observer.observationSettings?.base, calibrated.base)
    }
}

/// Journaux de l'observateur en fichiers par jour (v98, tâche 7).
final class MealDetectorObserverDailyTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("observer-daily-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testDetectorStateSmallHistoryAppended() throws {
        let tz = TimeZone(identifier: "Europe/Paris")!
        let therapy = TherapyValues(sensitivity: 30, carbRatio: 12, target: 110, suspendThreshold: 70, maxBolus: 10)
        let t0 = Date(timeIntervalSinceReferenceDate: 818_294_400)
        let glucose = stride(from: 0.0, through: 480, by: 5).map { m in
            GlucosePoint(date: t0.addingTimeInterval(m * 60), mgdl: 120 + 2.5 * 70 * KalmanCusumTests.absorbed(m - 240, tau: 45))
        }
        let meal = EnteredMeal(date: t0.addingTimeInterval(240 * 60), carbs: 70, moment: .lunch)
        let observer = MealDetectorObserver(directory: dir)
        var stateSizes: [Int] = []
        for (i, p) in glucose.enumerated() {
            observer.step(MealDetectorInput(date: p.date, timeZone: tz, glucose: Array(glucose[..<(i + 1)]), insulin: [],
                                            meals: p.date >= meal.date ? [meal] : [], habits: [], therapy: therapy))
            if i % 20 == 19 {
                JournalWriter.shared.flush()
                stateSizes.append((try? Data(contentsOf: dir.appendingPathComponent("meal-detections.json")).count) ?? 0)
            }
        }
        JournalWriter.shared.flush()
        // L'état ne grossit pas avec l'historique : même taille d'un bout à l'autre, et petit.
        XCTAssertLessThan(stateSizes.max() ?? .max, 1_000_000, "état des détecteurs (bornée par l'historique du lisseur)")
        let state = try String(contentsOf: dir.appendingPathComponent("meal-detections.json"))
        XCTAssertFalse(state.contains("\"detections\":[{"), "les détections ne sont plus dans le fichier d'état")
        // Les détections et le repas vu sont des lignes ajoutées.
        let days = dir.appendingPathComponent("meal-detector")
        let names = try FileManager.default.contentsOfDirectory(atPath: days.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("detections-") })
        XCTAssertTrue(names.contains { $0.hasPrefix("meals-") })
        XCTAssertEqual(MealDetectorObserver(directory: dir).readiness(for: MealDetectorChoice.cusumBase.rawValue,
                                                                    now: glucose.last!.date).evaluatedMeals, 1)
    }

    func testOldObserverFileMigrates() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 818_294_400)
        let detections = (0..<5).map { i in
            MealDetection(detector: MealDetectorChoice.cusumBase.rawValue, estimatedStart: t0.addingTimeInterval(Double(i) * 90_000),
                          detectedAt: t0.addingTimeInterval(Double(i) * 90_000 + 600), carbs: 40 + Double(i), confidence: 0.8)
        }
        let meals = (0..<3).map { EnteredMeal(date: t0.addingTimeInterval(Double($0) * 90_000), carbs: 50, moment: .lunch) }
        var old = MealDetectorObserver.Persisted()
        old.states = ["cusum": Data("etat".utf8)]
        old.detections = detections
        old.meals = meals
        old.hypoAfter = [detections[2].id]
        old.firstObservation = t0
        let original = try JSONEncoder().encode(old)
        let file = dir.appendingPathComponent("meal-detections.json")
        try original.write(to: file)

        let observer = MealDetectorObserver(directory: dir)
        XCTAssertEqual(observer.detections.map(\.id), detections.map(\.id))
        XCTAssertEqual(observer.firstObservation, t0)
        let readiness = observer.readiness(for: MealDetectorChoice.cusumBase.rawValue, now: t0.addingTimeInterval(10 * 86400))
        XCTAssertEqual(readiness.hyposAfterDetection, 1)
        XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("ancien")), original, "copie de l'ancien fichier")
        let small = try JSONDecoder().decode(MealDetectorObserver.Persisted.self, from: Data(contentsOf: file))
        XCTAssertTrue((small.detections ?? []).isEmpty)
        XCTAssertEqual(small.states["cusum"], Data("etat".utf8), "l'état des détecteurs est conservé")
        // Rouvert : mêmes détections, rien de doublé.
        XCTAssertEqual(MealDetectorObserver(directory: dir).detections.count, 5)
    }
}

extension MealDetectorPilotTests {
    func testDetectorSelectionTextReportsFallbackWithoutClaimingDetection() {
        for validated in [false, true] {
            let config = MealDetectorSettings(validated: validated)
            for choice in MealDetectorChoice.allCases {
                let message = choice.confirmationDescription(settings: config)
                let usesSignal = choice != .reference && validated
                XCTAssertEqual(message.contains("pente glycémique"), !usesSignal)
                XCTAssertEqual(message.contains("signal récent"), usesSignal)
                XCTAssertEqual(message.contains("reste en observation"), choice != .reference && !validated)
                if choice != .reference { XCTAssertTrue(message.contains(choice.label)) }
            }
        }
    }
}


extension MealDetectorPilotTests {
    func testReadCalibrationAndExplainFallback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = root.appendingPathComponent("calibration.json")
        XCTAssertEqual(MealCalibrationRead.read(from: url), .absent)
        XCTAssertEqual(MealDetectorSettings.load(from: url), .default)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("invalide".utf8).write(to: url)
        XCTAssertEqual(MealCalibrationRead.read(from: url), .unreadable)
        XCTAssertEqual(MealDetectorSettings.load(from: url), .default)
        for flag in [false, true] {
            let settings = MealDetectorSettings(version: 2, validated: flag, calibratedAt: at(9,0))
            try settings.save(to: url)
            XCTAssertEqual(MealCalibrationRead.read(from: url), .loaded(settings))
            XCTAssertEqual(MealDetectorSettings.load(from: url), settings)
        }
    }

    private func cycle(_ x: GhostInput, choice: MealDetectorChoice = .cusumHabits,
                       file: MealCalibrationRead = .absent) throws -> MealDetectorSnapshot {
        func run() -> (Double, MealEpisode?, MealAlert?) {
            MealPlanner.step(input: x, habits: [lunch], state: nil, previousMealDoses: [],
                             unforecastDoses: 0, requireFullHistory: true)
        }
        let direct = run()
        let result = MealDetectorDiagnostics.observing(x, choice: choice, calibration: file,
                                                        observed: file.settings, live: false) { run() }
        XCTAssertEqual(result.0, direct.0)
        XCTAssertEqual(result.1?.riseConfirmedAt, direct.1?.riseConfirmedAt)
        XCTAssertEqual(result.1?.anticipated, direct.1?.anticipated)
        XCTAssertEqual(result.2, direct.2)
        return try XCTUnwrap(MealDetectorDiagnostics.last)
    }

    func testLastCycleDistinguishesFalseTrueAndSlope() throws {
        let config = MealCalibrationRead.loaded(MealDetectorSettings(version: 2, validated: true, calibratedAt: at(8,0)))
        for flag in [false,true] {
            let state = try cycle(input(at(12,45), rise: flag), file: config)
            XCTAssertEqual(state.consultation, .detector(flag))
            XCTAssertEqual(state.supplied,flag)
            XCTAssertFalse(state.live)
        }
        for file in [MealCalibrationRead.absent, .unreadable, .loaded(.default)] {
            let state = try cycle(input(at(12,45), rise: nil), file: file)
            XCTAssertEqual(state.consultation, .slope(false))
            XCTAssertTrue(state.route.contains(file.label))
            XCTAssertNil(state.supplied)
        }
        let state = try cycle(input(at(12,45),rise:nil,curve:{ $0 >= 15 ? 130 : 130 + 2 * (15 - $0) }),choice:.reference)
        XCTAssertEqual(state.consultation,.slope(true))
        XCTAssertTrue(state.route.contains("référence"))
    }

    func testLastCycleSeparatesAvailableSignalAndActualUse() throws {
        let file = MealCalibrationRead.loaded(MealDetectorSettings(version: 2, validated: true))
        let yes = try cycle(input(at(2,30),rise:true),file:file)
        XCTAssertEqual(yes.supplied,true)
        XCTAssertEqual(yes.consultation,MealDetectorSnapshot.Consultation.none)
        let anticipated = try cycle(input(at(12,15),rise:false,curve:{ _ in 160 },predictedMin:160),file:file)
        XCTAssertEqual(anticipated.consultation,.anticipation)
        let before = MealDetectorDiagnostics.last
        _ = MealPlanner.step(input: input(at(12,45),rise:true),habits:[lunch],state:nil,
                             previousMealDoses:[],unforecastDoses:0,requireFullHistory:true)
        XCTAssertEqual(MealDetectorDiagnostics.last,before)
    }

    func testLastCycleDoesNotConflateFileAndRegistry() {
        var settings = MealDetectorSettings.default
        settings.base.habitsPrior.toggle()
        let x = input(at(12,45),rise:nil)
        MealDetectorDiagnostics.observing(x, choice:.cusumHabits, calibration:.loaded(settings),
                                            observed:.default, live:false) {}
        XCTAssertTrue(MealDetectorDiagnostics.last?.observation.contains("diffèrent") == true)
    }
}


extension MealDetectorPilotTests {
    private func scheduledLunch() -> GhostInput {
        var x = input(at(12, 45), rise: nil)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = paris
        x.meals = (1...42).map { day in
            MealRecord(date: calendar.date(byAdding: .day, value: -day, to: at(12,30))!, carbs: 50, moment: .lunch)
        }
        return x
    }

    private func changeLunch(_ x: GhostInput, minutes: Int?, day: String? = nil, order: Double = 0) -> MealDayChange {
        MealDayChange(day: day ?? MealDayChanges.dayName(x.date, timeZone: x.timeZone), moment: .lunch,
                      kind: minutes == nil ? .skipped : .deferred, minutes: minutes,
                      createdAt: x.date.addingTimeInterval(order))
    }

    private func assertLunch(_ x: GhostInput, offset: Double, expected: Date?, file: StaticString = #filePath, line: UInt = #line) {
        let config = AlgorithmSettings(usualStartOffsets: ["lunch": offset])
        let sample = MealDetectorObserver.input(from: x, insulin: [], daySettings: config)
        let independent = MealDayChanges.apply(MealHabits.habits(meals: x.meals, glucose: x.glucose, now: x.date,
                timeZone: x.timeZone, settings: config), changes: x.mealChanges ?? [], on: x.date, timeZone: x.timeZone)
        XCTAssertEqual(sample.cusumSchedule, independent, file: file, line: line)
        let today = DayKind.of(x.date, timeZone: x.timeZone)
        let meal = sample.cusumSchedule.first { $0.dayKind == today && $0.moment == .lunch }
        XCTAssertEqual(meal.flatMap { MealPlanner.startDate($0, on: x.date, timeZone: x.timeZone) }, expected,
                       file: file, line: line)
        let old = MealDetectorObserver.input(from: x, insulin: [])
        XCTAssertNil(old.daySchedule)
        XCTAssertEqual(sample.habits,old.habits)
        XCTAssertEqual(old.cusumSchedule,old.habits)
        XCTAssertEqual(sample.usualCarbs,old.usualCarbs)
        if let expected {
            XCTAssertEqual(KalmanCusumDetector.mealProbability(at: expected, habits: sample.cusumSchedule,
                                                               timeZone: x.timeZone),1,accuracy:1e-10)
        } else {
            XCTAssertEqual(KalmanCusumDetector.mealProbability(at:x.date,habits:sample.cusumSchedule,
                                                               timeZone:x.timeZone),0,accuracy:1e-10)
        }
    }

    func testSharedLunchUsesTheActiveOffsetOnlyOnce() {
        let x = scheduledLunch()
        assertLunch(x, offset: 15, expected: at(12,45))
        assertLunch(x, offset: 0, expected: at(12,30))
        assertLunch(x, offset: -20, expected: at(12,10))
        assertLunch(x, offset: 15, expected: at(12,45))
    }
    func testLunchReportIsAbsoluteAndLatestWins() {
        var x = scheduledLunch()
        x.mealChanges = [changeLunch(x, minutes: 797)]
        assertLunch(x, offset: 15, expected: at(13,17))
        x.mealChanges = [changeLunch(x, minutes: 823), changeLunch(x, minutes: 797,order:-12)]
        assertLunch(x, offset: 15, expected: at(13,43))
    }
    func testSkipAndInvalidDelayHaveNoPriorAtLunch() {
        var x = scheduledLunch()
        x.mealChanges = [changeLunch(x, minutes: nil)]
        assertLunch(x, offset: 15, expected: nil)
        x.mealChanges = [changeLunch(x, minutes: 1440)]
        assertLunch(x, offset: 15, expected: nil)
        x.mealChanges = []
        assertLunch(x, offset: 15, expected: at(12,45))
    }
    func testNoCarryIntoAnotherDayOrMeal() {
        var x = scheduledLunch()
        let yesterday = MealDayChanges.dayName(x.date.addingTimeInterval(-86400), timeZone:x.timeZone)
        var dinner = changeLunch(x,minutes:nil)
        dinner.moment = .dinner
        x.mealChanges = [changeLunch(x,minutes:800,day:yesterday), dinner]
        assertLunch(x, offset:15, expected:at(12,45))
    }
    func testEmptyCalendarNeverRestoresTheHistoricalPrior() {
        let x = scheduledLunch()
        var sample = MealDetectorObserver.input(from:x,insulin:[])
        XCTAssertFalse(sample.habits.isEmpty)
        sample.daySchedule = []
        XCTAssertTrue(sample.cusumSchedule.isEmpty)
    }
    func testDiagnoseActualPlannerIncludingAnIntentionalMismatch() {
        let x = scheduledLunch()
        let cfg = AlgorithmSettings(usualStartOffsets:["lunch":15])
        let sample = MealDetectorObserver.input(from:x,insulin:[],daySettings:cfg)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let journal = GhostJournal(fileURL: dir.appendingPathComponent("journal.json"), now:x.date)
        for plan in [sample.daySchedule, sample.habits, nil] {
            _ = MealDetectorDiagnostics.observing(x,choice:.cusumHabits,calibration:.absent,
                                                   observed:.default,live:false,daySchedule:plan) {
                GhostEngine.decide(x,journal:journal,settings:cfg,mode:.ghost)
            }
            let trace = MealDetectorDiagnostics.last
            XCTAssertEqual(trace?.sharedSchedule,plan.map { $0 == sample.daySchedule })
            if plan != nil {XCTAssertEqual(trace?.lunchTime,"12 h 45")}
            if plan == sample.habits {XCTAssertTrue(trace?.schedule.contains("diffèrent") == true)}
        }
        XCTAssertTrue(journal.decisions.isEmpty)
    }
}

// MARK: - V106, lot S : l'écran dit quel détecteur confirme la montée et ce qu'il manque pour valider le choix

extension MealDetectorPilotTests {
    private var calibrationFiles: [MealCalibrationRead] {
        [.absent, .unreadable, .loaded(.default),
         .loaded(MealDetectorSettings(version: 2, validated: false, calibratedAt: at(9, 0))),
         .loaded(MealDetectorSettings(version: 2, validated: true, calibratedAt: at(9, 0))),
         .loaded(MealDetectorSettings(version: 2, validated: true, calibratedAt: nil))]
    }

    /// Le détecteur affiché « en service » suit la condition du moteur (`GhostConnector.record`) : un choix autre que
    /// la référence ET des réglages validés. Dans tous les autres cas, la référence confirme la montée, et l'écran
    /// le dit.
    func testScreenNamesTheDetectorThatReallyConfirmsTheRise() {
        for choice in MealDetectorChoice.allCases {
            for file in calibrationFiles {
                let service = MealDetectorService(choice: choice, calibration: file)
                let engineUsesChoice = choice != .reference && file.settings.validated
                XCTAssertEqual(service.inService, engineUsesChoice ? choice : .reference, "\(choice) \(file)")
                XCTAssertEqual(service.chosen, choice)
            }
        }
        // Situation constatée : CUSUM avec habitudes choisi, aucun fichier calibré sur l'iPhone.
        let today = MealDetectorService(choice: .cusumHabits, calibration: .absent)
        XCTAssertEqual(today.inService, .reference)
        XCTAssertEqual(today.calibration, .missing)
    }

    /// Ce qu'il manque pour mettre le détecteur choisi en service : rien pour la référence ni après validation ;
    /// sinon la consigne dit s'il faut d'abord des réglages calibrés ou s'il reste à valider (Face ID).
    func testScreenSaysWhatIsMissingBeforeTheChosenDetectorDecides() {
        for file in calibrationFiles {
            XCTAssertNil(MealDetectorService(choice: .reference, calibration: file).nextStep, "\(file)")
        }
        for choice in [MealDetectorChoice.cusumBase, .cusumHabits] {
            for file in calibrationFiles {
                let service = MealDetectorService(choice: choice, calibration: file)
                let step = service.nextStep
                // La consigne annonce le bouton exactement quand l'écran l'affiche : réglages datés, non validés.
                let buttonShown = file.settings.calibratedAt != nil && !file.settings.validated
                XCTAssertEqual(service.calibration == .awaitingValidation, buttonShown, "\(file)")
                XCTAssertEqual(step?.contains("touche « Valider les réglages calibrés du détecteur »") == true,
                               buttonShown, "\(file)")
                XCTAssertEqual(step == nil, file.settings.validated, "\(file)")
                guard let step else { continue }
                XCTAssertTrue(step.contains(choice.label), step)
                if buttonShown {
                    XCTAssertTrue(step.contains("Face ID") && step.contains("comparaison"), step)
                } else {
                    XCTAssertTrue(step.contains("copiés sur cet iPhone"), step)
                    XCTAssertTrue(step.contains("bouton de validation s’affichera"), step)
                }
            }
        }
        XCTAssertTrue(MealDetectorService(choice: .cusumHabits, calibration: .unreadable).nextStep?
            .contains("illisible") == true)
    }

    // MARK: - Comparaison mesurée par le banc, affichée avant la validation (V106)

    private func figures(_ found: Int, _ unmatched: Int, night: Int, rise: Int, delay: Double?) -> MealDetectorComparison.Figures {
        MealDetectorComparison.Figures(mealsFound: found, unmatched: unmatched, unmatchedAtNight: night,
                                       unmatchedWithRise: rise, delayMinutes: delay)
    }

    private func comparison(days: Int = 40, meals: Int = 100, reference: MealDetectorComparison.Figures,
                            _ choice: MealDetectorChoice, _ candidate: MealDetectorComparison.Figures) -> MealDetectorComparison {
        MealDetectorComparison(testDays: days, meals: meals, reference: reference, candidates: [choice.rawValue: candidate])
    }

    /// Chiffres fictifs : le détecteur calibré retrouve plus de repas avec moins de détections sans repas saisi,
    /// mais davantage sans montée ensuite, davantage la nuit et une confirmation plus tardive.
    private var mixedComparison: MealDetectorComparison {
        comparison(reference: figures(50, 60, night: 8, rise: 40, delay: 30),
                   .cusumHabits, figures(60, 55, night: 12, rise: 25, delay: 45))
    }

    private var comparisonHeader: String {
        "Comparaison mesurée sur 40 jours d’essai et 100 repas saisis d’au moins 20 g. "
            + "Une détection est dite sans montée quand la glycémie ne gagne pas au moins 40 mg/dL dans les 90 minutes "
            + "qui suivent le début estimé."
    }

    private func metrics(_ variant: String, detected: Int, falseDay: Int, falseNight: Int, probable: Int,
                         delay: Double?) -> BenchMetrics {
        BenchMetrics(variant: variant, label: variant, days: 40, truthMeals: 100, detected: detected, sensitivity: nil,
                     delayMedian: delay, delayQ1: nil, delayQ3: nil, falseDay: falseDay, falseNight: falseNight,
                     probableUnentered: probable, carbBias: nil, carbMAE: nil, onsetErrorMedian: nil,
                     counterfactualTIR: nil)
    }

    /// Le banc range dans le fichier calibré ses comptes des jours d'essai, pour la référence et pour les deux
    /// détecteurs que l'écran propose. Les autres variantes de l'étude n'y vont pas.
    func testBenchRankingBecomesTheComparisonOfTheCalibrationFile() {
        let ranking = [metrics("cusum-adaptive", detected: 70, falseDay: 30, falseNight: 5, probable: 20, delay: 56),
                       metrics("cusum-habits", detected: 60, falseDay: 43, falseNight: 12, probable: 25, delay: 45),
                       metrics("cusum-base", detected: 58, falseDay: 44, falseNight: 12, probable: 26, delay: nil),
                       metrics("reference", detected: 50, falseDay: 52, falseNight: 8, probable: 40, delay: 30)]
        let built = MealDetectorComparison(ranking: ranking)
        XCTAssertEqual(built?.testDays, 40)
        XCTAssertEqual(built?.meals, 100)
        XCTAssertEqual(built?.reference, figures(50, 60, night: 8, rise: 40, delay: 30))
        XCTAssertEqual(built?.candidates, ["cusum-habits": figures(60, 55, night: 12, rise: 25, delay: 45),
                                           "cusum-base": figures(58, 56, night: 12, rise: 26, delay: nil)])
        XCTAssertNil(MealDetectorComparison(ranking: Array(ranking.dropLast())), "sans la référence, pas de comparaison")
    }

    /// Critère retenu avec l'utilisateur (Q1) : au moins aussi bien que la détection actuelle, c'est au moins autant de
    /// repas retrouvés ET pas plus de détections sans repas saisi.
    func testVerdictFollowsMealsFoundAndDetectionsWithoutEnteredMeal() {
        XCTAssertEqual(mixedComparison.verdict(for: .cusumHabits), .atLeastAsGood)
        XCTAssertNil(mixedComparison.verdict(for: .cusumBase), "aucun chiffre pour ce détecteur")
        XCTAssertNil(mixedComparison.verdict(for: .reference))
        let reference = figures(50, 60, night: 8, rise: 40, delay: 30)
        let fewerMeals = comparison(reference: reference, .cusumHabits, figures(49, 10, night: 0, rise: 10, delay: 20))
        XCTAssertEqual(fewerMeals.verdict(for: .cusumHabits), .notAsGood)
        let moreUnmatched = comparison(reference: reference, .cusumHabits, figures(80, 61, night: 0, rise: 61, delay: 20))
        XCTAssertEqual(moreUnmatched.verdict(for: .cusumHabits), .notAsGood)
        let equal = comparison(reference: reference, .cusumHabits, reference)
        XCTAssertEqual(equal.verdict(for: .cusumHabits), .atLeastAsGood)
    }

    /// L'écran donne les comptes des deux détecteurs, le verdict, et chaque point moins bon même quand le critère
    /// est rempli : rien n'est caché à celui qui valide.
    func testScreenShowsTheMeasuredComparisonBeforeValidation() {
        XCTAssertEqual(mixedComparison.lines(for: .cusumHabits), [
            comparisonHeader,
            "Kalman + CUSUM + habitudes : 60 repas retrouvés. 55 détections sans repas saisi, dont 30 sans montée et "
                + "12 la nuit. Confirmation en 45 min (médiane).",
            "Détection actuelle : 50 repas retrouvés. 60 détections sans repas saisi, dont 20 sans montée et 8 la nuit. "
                + "Confirmation en 30 min (médiane).",
            "Critère rempli : au moins autant de repas retrouvés et pas plus de détections sans repas saisi que la "
                + "détection actuelle.",
            "À savoir : davantage de détections sans montée (30 contre 20).",
            "À savoir : davantage de détections la nuit (12 contre 8). Le verrou de nuit bloque toute dose de repas "
                + "automatique entre 0 h et 6 h.",
            "À savoir : confirmation plus tardive de 15 min en médiane."
        ])
        XCTAssertEqual(mixedComparison.lines(for: .reference), [])
        XCTAssertEqual(mixedComparison.lines(for: .cusumBase), [], "aucun chiffre : rien d'affiché, rien d'inventé")
        // Critère rempli sans aucun point moins bon : aucune ligne « À savoir ».
        let reference = figures(50, 60, night: 8, rise: 40, delay: 30)
        let clean = comparison(reference: reference, .cusumHabits, figures(51, 60, night: 8, rise: 40, delay: 30))
        XCTAssertEqual(clean.lines(for: .cusumHabits).count, 4)
        XCTAssertFalse(clean.lines(for: .cusumHabits).contains { $0.hasPrefix("À savoir") })
    }

    func testScreenSaysWhenTheCalibratedDetectorIsNotAsGood() {
        let reference = figures(40, 30, night: 2, rise: 20, delay: nil)
        let worse = comparison(days: 28, meals: 60, reference: reference, .cusumBase,
                               figures(35, 36, night: 2, rise: 20, delay: 40))
        XCTAssertEqual(worse.lines(for: .cusumBase), [
            "Comparaison mesurée sur 28 jours d’essai et 60 repas saisis d’au moins 20 g. Une détection est dite sans "
                + "montée quand la glycémie ne gagne pas au moins 40 mg/dL dans les 90 minutes qui suivent le début estimé.",
            "Kalman + CUSUM : 35 repas retrouvés. 36 détections sans repas saisi, dont 16 sans montée et 2 la nuit. "
                + "Confirmation en 40 min (médiane).",
            "Détection actuelle : 40 repas retrouvés. 30 détections sans repas saisi, dont 10 sans montée et 2 la nuit.",
            "Critère non rempli : moins de repas retrouvés et plus de détections sans repas saisi que la détection "
                + "actuelle. La détection actuelle reste conseillée."
        ])
        let fewerMeals = comparison(reference: reference, .cusumBase, figures(39, 30, night: 2, rise: 20, delay: nil))
        XCTAssertEqual(fewerMeals.lines(for: .cusumBase).last,
                       "Critère non rempli : moins de repas retrouvés que la détection actuelle. "
                        + "La détection actuelle reste conseillée.")
        let moreUnmatched = comparison(reference: reference, .cusumBase, figures(40, 31, night: 2, rise: 20, delay: nil))
        XCTAssertEqual(moreUnmatched.lines(for: .cusumBase).last,
                       "Critère non rempli : plus de détections sans repas saisi que la détection actuelle. "
                        + "La détection actuelle reste conseillée.")
        // Accords : 0 et 1 restent au singulier.
        let small = comparison(reference: figures(1, 1, night: 0, rise: 1, delay: nil), .cusumBase,
                               figures(1, 0, night: 0, rise: 0, delay: nil))
        XCTAssertEqual(Array(small.lines(for: .cusumBase)[1...2]), [
            "Kalman + CUSUM : 1 repas retrouvé. 0 détection sans repas saisi, dont 0 sans montée et 0 la nuit.",
            "Détection actuelle : 1 repas retrouvé. 1 détection sans repas saisi, dont 0 sans montée et 0 la nuit."
        ])
    }

    /// La consigne de validation renvoie à la comparaison affichée quand le fichier calibré la contient pour le
    /// détecteur choisi ; sinon elle garde la consigne d'origine.
    func testValidationStepPointsToTheComparisonWhenTheFileCarriesIt() {
        let with = MealCalibrationRead.loaded(MealDetectorSettings(version: 2, validated: false, calibratedAt: at(9, 0),
                                                                   comparison: mixedComparison))
        let without = MealCalibrationRead.loaded(MealDetectorSettings(version: 2, validated: false, calibratedAt: at(9, 0)))
        let shown = MealDetectorService(choice: .cusumHabits, calibration: with).nextStep ?? ""
        XCTAssertTrue(shown.contains("Face ID") && shown.contains("comparaison"), shown)
        XCTAssertTrue(shown.contains("affichée ci-dessous"), shown)
        for (choice, file) in [(MealDetectorChoice.cusumHabits, without), (.cusumBase, with)] {
            let step = MealDetectorService(choice: choice, calibration: file).nextStep ?? ""
            XCTAssertTrue(step.contains("Face ID") && step.contains("comparaison"), step)
            XCTAssertFalse(step.contains("affichée ci-dessous"), step)
        }
    }

    /// Le fichier calibré garde la comparaison à la lecture et après la validation ; un fichier d'avant la V106,
    /// sans comparaison, se lit toujours.
    func testCalibrationFileKeepsTheComparisonThroughReadingAndValidation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("calibrage-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let written = MealDetectorSettings(version: 2, validated: false, calibratedAt: at(9, 0), comparison: mixedComparison)
        try written.save(to: url)
        let read = MealCalibrationRead.read(from: url)
        XCTAssertEqual(read.settings.comparison, mixedComparison)
        XCTAssertFalse(read.settings.validated)
        var validated = read.settings
        validated.validated = true
        try validated.save(to: url)
        let after = MealCalibrationRead.read(from: url).settings
        XCTAssertTrue(after.validated)
        XCTAssertEqual(after.comparison, mixedComparison)

        try MealDetectorSettings(version: 2, validated: false, calibratedAt: at(9, 0)).save(to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("comparison"))
        guard case .loaded(let old) = MealCalibrationRead.read(from: url) else { return XCTFail("fichier sans comparaison illisible") }
        XCTAssertNil(old.comparison)
        XCTAssertEqual(old.calibratedAt, at(9, 0))
    }
}
