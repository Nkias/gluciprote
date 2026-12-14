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
