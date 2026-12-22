import Foundation

/// Simulateur glucides et insuline (V102, point 1) : courbe minute par minute sur 4 h.
/// Calcul pur : rien n'est enregistré, rien n'est envoyé à Loop ni à la pompe.
///
/// Le moteur ne suit que les réglages en vigueur : ratio de l'heure choisie, sensibilité, cible et courbe
/// d'insuline de la date de chaque dose. La forme des courbes est celle de Loop (`LoopForecast`) : courbe
/// d'insuline exponentielle et absorption des glucides d'une saisie neuve. `CustomForecast` n'intervient pas.
///
/// Hypothèses : basale équilibrée, tendance du capteur ignorée, absorption des repas passés non corrigée par
/// le capteur.
enum MealSimulation {
    static let horizonMinutes = 240
    /// Alerte quand la courbe passe sous ce seuil, en mg/dL.
    static let lowAlertMgdl = 80.0
    /// Au-delà de ce retard sur l'heure actuelle, l'heure choisie est celle du lendemain.
    static let pastTolerance: TimeInterval = 15 * 60

    struct Input {
        /// Heure actuelle : celle à laquelle l'insuline active est connue.
        var now: Date
        /// Heure de départ de la simulation.
        var start: Date
        /// Dans l'unité des réglages ; nil : inconnue.
        var glucose: Double?
        var carbs: Double
        /// Insuline injectée pour le repas ; nil : inconnue.
        var units: Double?
        /// Minutes entre l'insuline et le repas : positif, insuline avant ; négatif, insuline après.
        var insulinLeadMinutes: Int = 0
        var startsFromZero: Bool = false
        /// Insuline active à `now` ; nil : inconnue, jamais comptée pour 0.
        var activeInsulin: Double?
        /// Repas et bolus déjà faits (`Store.insulinMeals`).
        var meals: [Meal] = []
    }

    struct Point: Identifiable, Equatable {
        let minute: Int
        let date: Date
        let value: Double
        var id: Int { minute }
    }

    struct Output {
        /// Hausse totale due aux glucides saisis, nil sans réglages utilisables.
        var carbRise: Double?
        /// Baisse totale due à l'insuline saisie (positive), nil si la dose ou la sensibilité est inconnue.
        var insulinFall: Double?
        /// Vide dès qu'une donnée manque.
        var points: [Point] = []
        /// Insuline active et glucides actifs comptés au départ (0 en partant de zéro) ; nil : inconnue.
        var activeInsulin: Double?
        var activeCarbs: Double = 0
        /// Insuline qui agit encore à la fin des 4 h.
        var insulinLeft: Double = 0

        var peak: Point? { points.max { $0.value < $1.value } }
        var lowest: Point? { points.min { $0.value < $1.value } }
        var final: Point? { points.last }
        /// Premier instant sous le seuil d'alerte.
        var firstLow: Point?
    }

    /// Réglages du simulateur : sensibilité et cible de Loop à l'heure choisie, repli sur ceux de Gluciprote.
    static func settings(_ base: Settings, hour: LoopHourTherapy?) -> Settings {
        var settings = base
        if let value = hour?.sensitivity, value > 0 { settings.sensitivity = value * base.glucoseUnit.fromMgdl }
        if let value = hour?.target, value > 0 { settings.targetGlucose = value * base.glucoseUnit.fromMgdl }
        return settings
    }

    /// Heure choisie (heures et minutes) ramenée à sa prochaine occurrence, à 15 minutes de retard près.
    static func resolvedStart(_ picked: Date, now: Date, calendar: Calendar = .current) -> Date {
        let time = calendar.dateComponents([.hour, .minute], from: picked)
        let current = calendar.dateComponents([.hour, .minute], from: now)
        if time == current { return now }
        let earliest = now.addingTimeInterval(-pastTolerance)
        return calendar.nextDate(after: earliest, matching: time, matchingPolicy: .nextTime) ?? now
    }

    /// Insuline active à `date`, à partir de la valeur connue à `now` : la part expliquée par les bolus notés suit
    /// leur courbe ; le reste (basale de Loop, dose inconnue ici) suit la courbe d'une dose arrivée à son pic à `now`.
    static func activeInsulin(at date: Date, now: Date, known: Double, meals: [Meal], settings: Settings) -> Double {
        let known = max(0, known)
        let doses = meals.filter { $0.bolus > 0 && $0.date <= now }
        func recorded(_ time: Date) -> Double {
            doses.reduce(0) { total, dose in
                total + dose.bolus * settings.insulinCurve(at: dose.date).remaining(time.timeIntervalSince(dose.date))
            }
        }
        let recordedNow = recorded(now)
        let explained = min(recordedNow, known)
        let fromDoses = recordedNow > 0 ? recorded(date) * explained / recordedNow : 0
        let curve = settings.insulinCurve(at: now)
        let age = curve.peak + curve.delay
        let share = curve.remaining(age + date.timeIntervalSince(now)) / curve.remaining(age)
        return fromDoses + (known - explained) * share
    }

    /// Absorption de Loop pour des glucides tout juste saisis, sans observation du capteur.
    private static func carbStatuses(_ entries: [(date: Date, grams: Double)], settings: Settings) -> [LoopForecast.CarbStatus] {
        LoopForecast.carbStatuses(entries: entries.map {
            (date: $0.date.timeIntervalSinceReferenceDate, grams: $0.grams,
             csf: settings.sensitivity / settings.carbRatio(at: $0.date))
        }, ice: [])
    }

    static func run(_ input: Input, settings: Settings) -> Output {
        var output = Output()
        let sensitivity = settings.sensitivity
        let ratio = settings.carbRatio(at: input.start)
        let usable = sensitivity > 0 && settings.carbRatiosArePositive
        let carbs = max(0, input.carbs)
        if usable { output.carbRise = carbs / ratio * sensitivity }
        if sensitivity > 0, let units = input.units { output.insulinFall = max(0, units) * sensitivity }

        let start = input.start.timeIntervalSinceReferenceDate
        let past = input.startsFromZero || !usable ? [] : carbStatuses(
            input.meals.filter { $0.carbs > 0 && $0.date <= input.now }.map { (date: $0.date, grams: $0.carbs) },
            settings: settings)
        output.activeCarbs = past.reduce(0) { $0 + $1.remaining(at: start) }

        func active(_ date: Date) -> Double? {
            if input.startsFromZero { return 0 }
            return input.activeInsulin.map {
                activeInsulin(at: date, now: input.now, known: $0, meals: input.meals, settings: settings)
            }
        }
        output.activeInsulin = active(input.start)

        guard usable, let glucose = input.glucose, let units = input.units.map({ max(0, $0) }),
              let activeAtStart = output.activeInsulin else { return output }

        // Le premier des deux (insuline ou repas) a lieu à l'heure de départ.
        let lead = Double(input.insulinLeadMinutes) * 60
        let injection = input.start.addingTimeInterval(max(0, -lead))
        let mealTime = input.start.addingTimeInterval(max(0, lead))
        let curve = settings.insulinCurve(at: injection)
        // Ratio de l'heure choisie, comme le calcul de la dose.
        let meal = LoopForecast.carbStatuses(entries: [(date: mealTime.timeIntervalSinceReferenceDate, grams: carbs,
                                                        csf: sensitivity / ratio)], ice: [])
        let statuses = past + (carbs > 0 ? meal : [])
        let absorbedAtStart = statuses.map { $0.absorbed(at: start) }

        output.points = (0...horizonMinutes).map { minute in
            let date = input.start.addingTimeInterval(Double(minute) * 60)
            var value = glucose
            for (status, before) in zip(statuses, absorbedAtStart) {
                value += status.csf * (status.absorbed(at: date.timeIntervalSinceReferenceDate) - before)
            }
            value -= units * sensitivity * (1 - curve.remaining(date.timeIntervalSince(injection)))
            value -= sensitivity * (activeAtStart - (active(date) ?? activeAtStart))
            return Point(minute: minute, date: date, value: max(0, value))
        }
        let end = input.start.addingTimeInterval(Double(horizonMinutes) * 60)
        output.insulinLeft = units * curve.remaining(end.timeIntervalSince(injection)) + (active(end) ?? 0)
        let threshold = lowAlertMgdl * settings.glucoseUnit.fromMgdl
        output.firstLow = output.points.first { $0.value < threshold }
        return output
    }

    /// Calcul inverse : la dose de l'écran Repas, avec ses entrées et ses protections (`BolusCalculator.compute`),
    /// l'insuline active réelle même en partant de zéro. nil si la glycémie ou l'insuline active est inconnue.
    static func mealScreenDose(carbs: Double, glucose: Double?, resugar: Bool, insulinOnBoard: Double?,
                               meals: [Meal], settings: Settings, at date: Date) -> BolusResult? {
        guard settings.carbRatiosArePositive, settings.sensitivity > 0, let glucose, let insulinOnBoard else { return nil }
        return BolusCalculator.compute(
            carbs: carbs, glucose: glucose, settings: settings, at: date, resugar: resugar,
            insulinOnBoard: insulinOnBoard,
            carbsOnBoard: GlucoseModel.carbsOnBoard(meals: meals, at: date),
            carbsOnBoardInsulin: GlucoseModel.carbsOnBoardInsulin(meals: meals, at: date, settings: settings)
        )
    }
}
