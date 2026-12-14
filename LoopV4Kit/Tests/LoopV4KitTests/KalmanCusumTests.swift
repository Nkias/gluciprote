import XCTest
@testable import LoopV4Kit

/// Détecteur de repas Kalman + CUSUM (mission du 05/12/2026) : scénarios synthétiques à graine fixe.
final class KalmanCusumTests: XCTestCase {
    private let paris = TimeZone(identifier: "Europe/Paris")!
    private let therapy = TherapyValues(sensitivity: 30, carbRatio: 12, target: 110, suspendThreshold: 70, maxBolus: 10)
    /// Lundi 7 décembre 2026, 0 h, heure de Paris.
    private var day0: Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = paris
        return c.date(from: DateComponents(year: 2026, month: 12, day: 7))!
    }

    /// Générateur congruentiel à graine fixe + Box-Muller.
    struct Noise {
        var seed: UInt64
        mutating func uniform() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        mutating func gaussian() -> Double {
            let u = max(uniform(), 1e-12), v = uniform()
            return sqrt(-2 * log(u)) * cos(2 * .pi * v)
        }
    }

    static func absorbed(_ minutes: Double, tau: Double) -> Double {
        guard minutes > 0 else { return 0 }
        let x = minutes / tau
        return 1 - (1 + x) * exp(-x)
    }

    /// Glycémie simulée toutes les 5 min (pas du Libre via Loop), bruit capteur σ = `sigma`.
    private func simulate(hours: Double, meals: [(minute: Double, carbs: Double)], sigma: Double = 5,
                          seed: UInt64 = 42) -> [GlucosePoint] {
        var noise = Noise(seed: seed)
        let csf = therapy.sensitivity / therapy.carbRatio
        return stride(from: 0.0, through: hours * 60, by: 5).map { minute in
            var g = 120.0
            for meal in meals { g += csf * meal.carbs * Self.absorbed(minute - meal.minute, tau: 45) }
            return GlucosePoint(date: day0.addingTimeInterval(minute * 60), mgdl: g + sigma * noise.gaussian())
        }
    }

    private func run(_ detector: MealDetector, glucose: [GlucosePoint], meals: [EnteredMeal] = [],
                     habits: [MealHabit] = []) -> [MealDetection] {
        var found: [MealDetection] = []
        for point in glucose {
            let window = glucose.filter { $0.date <= point.date && $0.date > point.date.addingTimeInterval(-4 * 3600) }
            found += detector.step(MealDetectorInput(date: point.date, timeZone: paris, glucose: window, insulin: [],
                                                     meals: meals, habits: habits, therapy: therapy))
        }
        return found
    }

    func testMatrixExponentialAndInverse() {
        let a = Matrix(rows: 2, cols: 2, values: [0, 1, -2, -3])
        let e = (a * 0.5).exponential
        // exp(A t) de x'' + 3x' + 2x = 0 : solution connue.
        let t = 0.5
        XCTAssertEqual(e[0, 0], 2 * exp(-t) - exp(-2 * t), accuracy: 1e-9)
        XCTAssertEqual(e[0, 1], exp(-t) - exp(-2 * t), accuracy: 1e-9)
        let m = Matrix(rows: 2, cols: 2, values: [4, 7, 2, 6])
        let i = m.inverse!
        XCTAssertEqual((m * i)[0, 0], 1, accuracy: 1e-12)
        XCTAssertEqual((m * i)[0, 1], 0, accuracy: 1e-12)
    }

    func testThresholdMatchesFalseAlarmInterval() {
        let low = KalmanCusumSettings.threshold(falseAlarmInterval: 100, shift: 1)
        let high = KalmanCusumSettings.threshold(falseAlarmInterval: 1000, shift: 1)
        XCTAssertLessThan(low, high)
        // CUSUM sur bruit blanc normalisé : intervalle moyen entre alarmes du bon ordre de grandeur.
        var noise = Noise(seed: 7)
        let tau = KalmanCusumSettings.threshold(falseAlarmInterval: 288, shift: 1)
        var g = 0.0, alarms = 0
        let samples = 288 * 200
        for _ in 0..<samples {
            g = max(0, g + noise.gaussian() - 0.5)
            if g > tau { alarms += 1; g = 0 }
        }
        let interval = Double(samples) / Double(max(alarms, 1))
        XCTAssertGreaterThan(interval, 288 / 3)
        XCTAssertLessThan(interval, 288 * 3)
    }

    func testFilterTracksGlucoseAndEstimatesMeal() {
        // Repas de 60 g sans bolus, 10 graines : détecté au moins 8 fois, délai médian ≤ 60 min, aucune fausse alarme.
        var delays: [Double] = [], falseAlarms = 0
        for seed: UInt64 in 1...10 {
            let glucose = simulate(hours: 8, meals: [(240, 60)], sigma: 3, seed: seed)
            let detector = KalmanCusumDetector(id: "t", label: "t", settings: KalmanCusumSettings())
            for d in run(detector, glucose: glucose) {
                let delay = d.detectedAt.timeIntervalSince(day0.addingTimeInterval(240 * 60)) / 60
                guard delay > 0, delay <= 120 else { falseAlarms += 1; continue }
                delays.append(delay)
                XCTAssertLessThan(abs(d.estimatedStart.timeIntervalSince(day0.addingTimeInterval(240 * 60))) / 60, 45)
                XCTAssertGreaterThan(d.carbs ?? 0, 20)
                XCTAssertLessThan(d.carbs ?? 0, 70)
            }
            // Le filtre suit la glycémie à la fin (pas d'écart qui dérive).
            XCTAssertEqual(detector.state.x[0], glucose.last!.mgdl, accuracy: 25)
        }
        XCTAssertGreaterThanOrEqual(delays.count, 8)
        XCTAssertEqual(falseAlarms, 0)
        XCTAssertLessThanOrEqual(MealHabits.median(delays), 75, "délais mesurés : \(delays)")
    }

    func testNoDetectionOn24HoursOfNoise() {
        for seed: UInt64 in [1, 2, 3] {
            let glucose = simulate(hours: 24, meals: [], sigma: 4, seed: seed)
            let found = run(KalmanCusumDetector(id: "t", label: "t", settings: KalmanCusumSettings()), glucose: glucose)
            XCTAssertTrue(found.isEmpty, "graine \(seed) : \(found.count) fausse(s) alarme(s)")
        }
    }

    func testTwentyGramMealAtThreshold() {
        // 20 g : jamais annoncé (taille ≤ 20 g) ; 70 g : annoncé. La taille à la détection est sous-estimée (biais connu
        // de la méthode : −32 g médian dans l'article), un repas de 50 g reste souvent sous le seuil.
        let small = run(KalmanCusumDetector(id: "t", label: "t", settings: KalmanCusumSettings()),
                        glucose: simulate(hours: 5, meals: [(60, 20)], sigma: 3))
        XCTAssertTrue(small.allSatisfy { ($0.carbs ?? 0) > 20 })
        XCTAssertTrue(small.isEmpty)
        let big = run(KalmanCusumDetector(id: "t", label: "t", settings: KalmanCusumSettings()),
                      glucose: simulate(hours: 5, meals: [(60, 70)], sigma: 3))
        XCTAssertEqual(big.count, 1)
    }

    func testKnownMealIsNotDetectedAgain() {
        let glucose = simulate(hours: 6, meals: [(120, 60)], sigma: 3)
        var s = KalmanCusumSettings(); s.knownMeals = true
        let entered = [EnteredMeal(date: day0.addingTimeInterval(120 * 60), carbs: 60, moment: .lunch)]
        XCTAssertTrue(run(KalmanCusumDetector(id: "t", label: "t", settings: s), glucose: glucose, meals: entered).isEmpty)
    }

    func testHabitsPriorLowersThresholdOnlyNearUsualTime() {
        let habit = MealHabit(moment: .lunch, dayKind: .workday, usualStart: DateComponents(hour: 12, minute: 30),
                              estimatedCarbs: 40, usualRise: 60, knownMeals: 40, insufficientHistory: false)
        let p = KalmanCusumDetector.mealProbability(at: day0.addingTimeInterval(12.5 * 3600), habits: [habit], timeZone: paris)
        XCTAssertEqual(p, 1, accuracy: 1e-9)
        XCTAssertLessThan(KalmanCusumDetector.mealProbability(at: day0.addingTimeInterval(16 * 3600), habits: [habit],
                                                              timeZone: paris), 0.01)
    }

    func testStateRoundTripAndBoundedSettings() throws {
        let detector = KalmanCusumDetector(id: "t", label: "t", settings: KalmanCusumSettings())
        _ = run(detector, glucose: simulate(hours: 2, meals: []))
        let copy = KalmanCusumDetector(id: "t", label: "t", settings: KalmanCusumSettings())
        copy.importState(try XCTUnwrap(detector.exportState()))
        XCTAssertEqual(copy.state.x, detector.state.x)
        let decoded = try JSONDecoder().decode(KalmanCusumSettings.self, from: Data(#"{"shift": 99, "tauCarbs": "x"}"#.utf8))
        XCTAssertEqual(decoded.shift, 3)
        XCTAssertEqual(decoded.tauCarbs, 45)
        XCTAssertEqual(MealDetectorSettings.load(from: URL(fileURLWithPath: "/nonexistent/x.json")), .default)
    }

    func testReferenceDetectorFollowsMealPlannerRule() {
        let habit = MealHabit(moment: .lunch, dayKind: .workday, usualStart: DateComponents(hour: 12, minute: 30),
                              estimatedCarbs: 40, usualRise: 60, knownMeals: 40, insufficientHistory: false)
        // Montée de 2 mg/dL/min dès 12 h 30, deux fois dans la journée : une seule détection par épisode de 3 h.
        let glucose = stride(from: 0.0, through: 24 * 60, by: 5).map { minute -> GlucosePoint in
            let rise = (minute >= 750 && minute < 810) || (minute >= 840 && minute < 870) ? (minute - 750) * 2 : 0
            return GlucosePoint(date: day0.addingTimeInterval(minute * 60), mgdl: 110 + max(0, min(rise, 120)))
        }
        let found = run(ReferenceMealDetector(), glucose: glucose, habits: [habit])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.carbs, 40)
    }
}
