import Foundation

// Banc d'essai des détecteurs de repas (mission du 05/12/2026) : rejeu de l'historique, détecteur contre détecteur,
// sur les mêmes jours. Vérité terrain : les repas saisis. Déterministe (aucun tirage aléatoire) : deux rejeux
// donnent le même résultat. Les résultats ne sont PAS une preuve de sécurité clinique.

/// Jeu de données de rejeu, produit par `outils/meal-detect/exporter.py` (dates en secondes depuis 2001).
public struct ReplayDataset: Codable, Sendable {
    public struct CarbRatioSegment: Codable, Sendable {
        public var startMinutes: Int
        public var grams: Double
    }

    public var timeZone: String
    public var sensitivity: Double
    public var carbRatio: Double
    public var carbRatioSegments: [CarbRatioSegment]
    public var insulinPeakMinutes: Double
    public var glucose: [GlucosePoint]
    public var meals: [EnteredMeal]
    public var insulin: [InsulinDose]

    public init(timeZone: String, sensitivity: Double, carbRatio: Double, carbRatioSegments: [CarbRatioSegment] = [],
                insulinPeakMinutes: Double = 75, glucose: [GlucosePoint], meals: [EnteredMeal], insulin: [InsulinDose]) {
        self.timeZone = timeZone
        self.sensitivity = sensitivity
        self.carbRatio = carbRatio
        self.carbRatioSegments = carbRatioSegments
        self.insulinPeakMinutes = insulinPeakMinutes
        self.glucose = glucose.sorted { $0.date < $1.date }
        self.meals = meals.sorted { $0.date < $1.date }
        self.insulin = insulin.sorted { $0.date < $1.date }
    }

    public var zone: TimeZone { TimeZone(identifier: timeZone) ?? .current }

    func carbRatio(at date: Date) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.hour, .minute], from: date)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        let sorted = carbRatioSegments.sorted { $0.startMinutes < $1.startMinutes }
        // Avant le premier segment : le dernier de la veille.
        return sorted.last(where: { $0.startMinutes <= minutes })?.grams ?? sorted.last?.grams ?? carbRatio
    }

    /// Jours entiers (minuit local) couverts par les glycémies.
    public var days: [Date] {
        guard let first = glucose.first?.date, let last = glucose.last?.date else { return [] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        var day = cal.startOfDay(for: first)
        if day < first { day = cal.date(byAdding: .day, value: 1, to: day)! }
        var result: [Date] = []
        while let next = cal.date(byAdding: .day, value: 1, to: day), next <= last {
            result.append(day)
            day = next
        }
        return result
    }
}

/// Une variante du banc : un détecteur fabriqué à neuf pour chaque rejeu.
public struct BenchVariant {
    public var id: String
    public var label: String
    /// Le détecteur connaît les repas saisis : il ne doit détecter que les repas non saisis ou l'écart.
    public var knowsEnteredMeals: Bool
    public var make: () -> MealDetector

    public init(id: String, label: String, knowsEnteredMeals: Bool = false, make: @escaping () -> MealDetector) {
        self.id = id
        self.label = label
        self.knowsEnteredMeals = knowsEnteredMeals
        self.make = make
    }

    public static func reference() -> BenchVariant {
        BenchVariant(id: "reference", label: "Référence (actuelle)") { ReferenceMealDetector() }
    }

    public static func cusum(_ id: String, _ label: String, _ settings: KalmanCusumSettings) -> BenchVariant {
        BenchVariant(id: id, label: label, knowsEnteredMeals: settings.knownMeals) {
            KalmanCusumDetector(id: id, label: label, settings: settings)
        }
    }
}

/// Repas de la vérité terrain : saisies à moins de 45 min réunies (heure de la première, glucides additionnés).
public struct TruthMeal: Equatable, Sendable {
    public var date: Date
    public var carbs: Double
    public var moment: MealMoment
}

public struct BenchMetrics: Equatable, Sendable {
    public var variant: String
    public var label: String
    public var days: Int
    public var truthMeals: Int
    public var detected: Int
    /// nil quand le détecteur connaît les repas saisis (il n'a pas à les détecter).
    public var sensitivity: Double?
    public var delayMedian: Double?
    public var delayQ1: Double?
    public var delayQ3: Double?
    public var falseDay: Int
    public var falseNight: Int
    /// Fausses alarmes suivies d'une montée ≥ 40 mg/dL : probablement un repas non saisi (à confirmer).
    public var probableUnentered: Int
    public var carbBias: Double?
    public var carbMAE: Double?
    public var onsetErrorMedian: Double?
    /// Estimation contrefactuelle (modèle de prévision), PAS une mesure : temps dans 70–180 sur les 4 h après les
    /// repas si la seule dose de repas était celle déclenchée par la détection.
    public var counterfactualTIR: Double?

    public var falsePerDay: Double { days > 0 ? Double(falseDay) / Double(days) : 0 }
    public var falseNightPerDay: Double { days > 0 ? Double(falseNight) / Double(days) : 0 }

    /// Score de calibrage et de classement (documenté dans le rapport) : sensibilité, pénalités au-delà de 1 fausse
    /// alarme par jour en journée et de 0,2 la nuit, et délai.
    public var score: Double {
        let s = sensitivity ?? 0
        return s - 0.25 * max(0, falsePerDay - 1) - 0.5 * max(0, falseNightPerDay - 0.2) - 0.002 * (delayMedian ?? 120)
    }
}

public enum MealDetectorBench {
    public static let matchBefore = 15.0 * 60       // détection jusqu'à 15 min avant l'heure saisie
    public static let matchAfter = 120.0 * 60       // et jusqu'à 2 h après
    public static let minTruthCarbs = 20.0
    static let windowHours = 4.0

    public static func truth(_ meals: [EnteredMeal]) -> [TruthMeal] {
        var merged: [TruthMeal] = []
        for meal in meals.sorted(by: { $0.date < $1.date }) where meal.carbs.isFinite && meal.carbs > 0 {
            if let last = merged.last, meal.date.timeIntervalSince(last.date) < MealHabits.sameMealMinutes * 60 {
                merged[merged.count - 1].carbs += meal.carbs
            } else {
                merged.append(TruthMeal(date: meal.date, carbs: meal.carbs, moment: meal.moment))
            }
        }
        return merged
    }

    /// Rejoue un détecteur sur [start ; end[, toutes les 5 min. Habitudes recalculées chaque jour à minuit à partir des
    /// seuls repas d'avant (jamais de regard vers le futur). `probe` est appelé après chaque pas (calibrage).
    public static func replay(_ dataset: ReplayDataset, variant: BenchVariant, start: Date, end: Date,
                              probe: ((Date, MealDetector) -> Void)? = nil) -> [MealDetection] {
        let detector = variant.make()
        let zone = dataset.zone
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let glucose = dataset.glucose
        let records = dataset.meals.map { MealRecord(date: $0.date, carbs: $0.carbs, moment: $0.moment) }
        var habits: [MealHabit] = []
        var usual: [MealMoment: Double] = [:]
        var habitsDay: Date?
        var gLo = 0, gHi = 0, iLo = 0, iHi = 0
        var detections: [UUID: MealDetection] = [:]
        var order: [UUID] = []
        // Départ 4 h avant pour amorcer le filtre (sans compter ses détections).
        var t = start.addingTimeInterval(-windowHours * 3600)
        while t < end {
            let day = cal.startOfDay(for: t)
            if habitsDay != day {
                habitsDay = day
                let before = records.filter { $0.date < day }
                let recentGlucose = glucose.filter { $0.date < day && $0.date >= day.addingTimeInterval(-30 * 86400) }
                habits = MealHabits.habits(meals: before, glucose: recentGlucose, now: day, timeZone: zone)
                usual = MealDetectorInput.medianCarbs(dataset.meals.filter { $0.date < day })
            }
            while gHi < glucose.count && glucose[gHi].date <= t { gHi += 1 }
            while gLo < gHi && glucose[gLo].date < t.addingTimeInterval(-windowHours * 3600) { gLo += 1 }
            while iHi < dataset.insulin.count && dataset.insulin[iHi].date <= t { iHi += 1 }
            while iLo < iHi && dataset.insulin[iLo].date < t.addingTimeInterval(-windowHours * 3600) { iLo += 1 }
            let meals = variant.knowsEnteredMeals
                ? dataset.meals.filter { $0.date <= t && $0.date > t.addingTimeInterval(-6 * 3600) } : []
            let therapy = TherapyValues(sensitivity: dataset.sensitivity, carbRatio: dataset.carbRatio(at: t),
                                        target: 110, suspendThreshold: 70, maxBolus: 10)
            let input = MealDetectorInput(date: t, timeZone: zone, glucose: Array(glucose[gLo..<gHi]),
                                          insulin: Array(dataset.insulin[iLo..<iHi]), meals: meals, habits: habits,
                                          usualCarbs: usual, therapy: therapy,
                                          insulinPeakMinutes: dataset.insulinPeakMinutes)
            for d in detector.step(input) where d.detectedAt >= start {
                if detections[d.id] == nil { order.append(d.id) }
                detections[d.id] = d
            }
            probe?(t, detector)
            t = t.addingTimeInterval(300)
        }
        return order.compactMap { detections[$0] }
    }

    /// Compare les détections aux repas saisis sur [start ; end[.
    public static func evaluate(_ dataset: ReplayDataset, variant: BenchVariant, detections: [MealDetection],
                                start: Date, end: Date) -> BenchMetrics {
        let zone = dataset.zone
        let allTruth = truth(dataset.meals).filter { $0.date >= start && $0.date < end }
        let truthMeals = allTruth.filter { $0.carbs >= minTruthCarbs }
        var matched: [Int: MealDetection] = [:]
        var falseDay = 0, falseNight = 0, probable = 0
        for d in detections.sorted(by: { $0.detectedAt < $1.detectedAt }) {
            let near = allTruth.enumerated().filter {
                d.detectedAt >= $0.element.date.addingTimeInterval(-matchBefore)
                    && d.detectedAt <= $0.element.date.addingTimeInterval(matchAfter)
            }
            if near.isEmpty {
                if KalmanCusumDetector.isNight(d.detectedAt, timeZone: zone) { falseNight += 1 } else { falseDay += 1 }
                if rise(after: d.estimatedStart, in: dataset.glucose) >= 40 { probable += 1 }
                continue
            }
            // Le premier repas de ≥ 20 g pas encore apparié ; sinon doublon ou petit repas : neutre.
            if let first = near.first(where: { $0.element.carbs >= minTruthCarbs }),
               let index = truthMeals.firstIndex(of: first.element), matched[index] == nil {
                matched[index] = d
            }
        }
        let days = Int((end.timeIntervalSince(start) / 86400).rounded())
        let pairs = matched.map { (truthMeals[$0.key], $0.value) }
        let delays = pairs.map { $0.1.detectedAt.timeIntervalSince($0.0.date) / 60 }.sorted()
        let carbErrors = pairs.compactMap { p in p.1.bestCarbs.map { $0 - p.0.carbs } }
        let onset = pairs.map { $0.1.estimatedStart.timeIntervalSince($0.0.date) / 60 }
        var metrics = BenchMetrics(
            variant: variant.id, label: variant.label, days: days, truthMeals: truthMeals.count, detected: matched.count,
            sensitivity: variant.knowsEnteredMeals ? nil
                : (truthMeals.isEmpty ? nil : Double(matched.count) / Double(truthMeals.count)),
            delayMedian: quantile(delays, 0.5), delayQ1: quantile(delays, 0.25), delayQ3: quantile(delays, 0.75),
            falseDay: falseDay, falseNight: falseNight, probableUnentered: probable,
            carbBias: carbErrors.isEmpty ? nil : MealHabits.median(carbErrors),
            carbMAE: carbErrors.isEmpty ? nil : carbErrors.map(abs).reduce(0, +) / Double(carbErrors.count),
            onsetErrorMedian: onset.isEmpty ? nil : MealHabits.median(onset), counterfactualTIR: nil)
        if !variant.knowsEnteredMeals {
            metrics.counterfactualTIR = counterfactualTIR(dataset, truthMeals: truthMeals, matched: matched)
        }
        return metrics
    }

    /// Montée maximale sur les 90 min qui suivent `start`.
    static func rise(after start: Date, in glucose: [GlucosePoint]) -> Double {
        let window = glucose.filter { $0.date >= start && $0.date <= start.addingTimeInterval(90 * 60) }
        guard let first = window.first else { return 0 }
        return (window.map(\.mgdl).max() ?? first.mgdl) - first.mgdl
    }

    static func quantile(_ sorted: [Double], _ q: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let position = q * Double(sorted.count - 1)
        let lo = Int(position.rounded(.down)), hi = Int(position.rounded(.up))
        return sorted[lo] + (sorted[hi] - sorted[lo]) * (position - Double(lo))
    }

    /// Part d'insuline déjà agi après `minutes` (modèle exponentiel de Loop, pic 75 min, durée 6 h).
    static func insulinActed(_ minutes: Double, peak: Double = 75, duration: Double = 360) -> Double {
        guard minutes > 0 else { return 0 }
        guard minutes < duration else { return 1 }
        let tau = peak * (1 - peak / duration) / (1 - 2 * peak / duration)
        let a = 2 * tau / duration
        let s = 1 / (1 - a + (1 + a) * exp(-duration / tau))
        let remaining = 1 - s * (1 - a) * ((pow(minutes, 2) / (tau * duration * (1 - a)) - minutes / tau - 1)
            * exp(-minutes / tau) + 1)
        return min(1, max(0, 1 - remaining))
    }

    /// Temps dans la cible contrefactuel (ESTIMATION) : sur les 4 h après chaque repas de la vérité terrain, la
    /// glycémie réelle, moins l'effet des bolus réellement faits pour ce repas, plus l'effet de la dose que la
    /// détection aurait déclenchée (80 % des glucides estimés, comme le plafond de `MealPlanner`). Repas manqué :
    /// aucune dose. Suppose le modèle d'insuline exact et la sensibilité constante.
    static func counterfactualTIR(_ dataset: ReplayDataset, truthMeals: [TruthMeal], matched: [Int: MealDetection]) -> Double? {
        let isf = dataset.sensitivity
        var inRange = 0, total = 0
        for (index, meal) in truthMeals.enumerated() {
            let end = meal.date.addingTimeInterval(4 * 3600)
            let real = dataset.insulin.filter {
                $0.units > 0 && $0.date >= meal.date.addingTimeInterval(-30 * 60) && $0.date <= meal.date.addingTimeInterval(60 * 60)
            }
            let detection = matched[index]
            let doseUnits = detection.flatMap { d in d.bestCarbs.map { 0.8 * $0 / dataset.carbRatio(at: d.detectedAt) } } ?? 0
            for point in dataset.glucose where point.date >= meal.date && point.date <= end {
                var g = point.mgdl
                for dose in real {
                    g += isf * dose.units * insulinActed(point.date.timeIntervalSince(dose.date) / 60,
                                                         peak: dataset.insulinPeakMinutes)
                }
                if let d = detection {
                    g -= isf * doseUnits * insulinActed(point.date.timeIntervalSince(d.detectedAt) / 60,
                                                        peak: dataset.insulinPeakMinutes)
                }
                total += 1
                if g >= 70 && g <= 180 { inRange += 1 }
            }
        }
        return total > 0 ? Double(inRange) / Double(total) : nil
    }

    // MARK: - Calibrage

    /// Seuil h_d : 95e centile du taux de glucides estimé les nuits (0 h – 6 h) sans repas saisi entre 22 h et 6 h.
    /// L'article prend le maximum sur 6 h de nuit de patients virtuels ; sur des nuits réelles (phénomène de l'aube,
    /// basale imparfaite, capteur), le maximum est dominé par quelques pas aberrants : choix noté dans le rapport.
    public static func nightCarbRateThreshold(_ dataset: ReplayDataset, settings: KalmanCusumSettings, start: Date,
                                              end: Date, quantileLevel: Double = 0.95) -> Double {
        var probeSettings = settings
        probeSettings.carbRateThreshold = 0
        probeSettings.falseAlarmInterval = 10_000
        probeSettings.nightFalseAlarmInterval = 20_000
        let zone = dataset.zone
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let mealDates = dataset.meals.map(\.date)
        var samples: [Double] = []
        _ = replay(dataset, variant: .cusum("probe", "probe", probeSettings), start: start, end: end) { t, detector in
            guard KalmanCusumDetector.isNight(t, timeZone: zone), let k = detector as? KalmanCusumDetector else { return }
            let day = cal.startOfDay(for: t)
            let quiet = !mealDates.contains { $0 >= day.addingTimeInterval(-2 * 3600) && $0 <= day.addingTimeInterval(6 * 3600) }
            if quiet { samples.append(k.carbRate) }
        }
        guard let value = quantile(samples.sorted(), quantileLevel) else { return settings.carbRateThreshold }
        return min(value, 0.5)
    }

    public struct CalibrationResult {
        public var settings: KalmanCusumSettings
        public var trainingMetrics: BenchMetrics
        public var tried: Int
    }

    /// Grille sur (m, τ_d, R, bruit repas, γ), h_d fixé sur les nuits sans repas pour chaque modèle. Les jours
    /// d'entraînement seuls servent : jamais d'évaluation sur eux dans le classement.
    public static func calibrate(_ dataset: ReplayDataset, start: Date, end: Date, base: KalmanCusumSettings = KalmanCusumSettings(),
                                 shifts: [Double] = [0.5, 0.75, 1.0], tauCarbs: [Double] = [30, 45, 75],
                                 sensorVariances: [Double] = [10, 20, 40], mealNoises: [Double] = [1e-8, 1e-7, 1e-6],
                                 intervals: [Double] = [144, 288, 576], progress: ((String) -> Void)? = nil) -> CalibrationResult {
        var best: (KalmanCusumSettings, BenchMetrics)?
        var tried = 0
        for tau in tauCarbs {
            for r in sensorVariances {
                for q in mealNoises {
                    var model = base
                    model.tauCarbs = tau; model.sensorVariance = r; model.mealNoise = q
                    model.carbRateThreshold = nightCarbRateThreshold(dataset, settings: model, start: start, end: end)
                    for m in shifts {
                        for gamma in intervals {
                            var s = model
                            s.shift = m; s.falseAlarmInterval = gamma; s.nightFalseAlarmInterval = gamma * 3
                            let variant = BenchVariant.cusum("calibrage", "calibrage", s)
                            let found = replay(dataset, variant: variant, start: start, end: end)
                            let metrics = evaluate(dataset, variant: variant, detections: found, start: start, end: end)
                            tried += 1
                            if best == nil || metrics.score > best!.1.score { best = (s, metrics) }
                        }
                    }
                    progress?("τd \(tau) R \(r) q \(q) : meilleur score \(String(format: "%.3f", best?.1.score ?? 0))")
                }
            }
        }
        return CalibrationResult(settings: best!.0.bounded, trainingMetrics: best!.1, tried: tried)
    }

    /// Validation par blocs de jours, vers l'avant : entraînement sur les jours passés, test sur les 7 jours suivants.
    public static func folds(days: [Date], minTrainingDays: Int = 21, testDays: Int = 7) -> [(train: Range<Int>, test: Range<Int>)] {
        var result: [(Range<Int>, Range<Int>)] = []
        var cut = minTrainingDays
        while cut + testDays <= days.count {
            result.append((0..<cut, cut..<(cut + testDays)))
            cut += testDays
        }
        if cut < days.count && cut >= minTrainingDays { result.append((0..<cut, cut..<days.count)) }
        return result
    }
}
