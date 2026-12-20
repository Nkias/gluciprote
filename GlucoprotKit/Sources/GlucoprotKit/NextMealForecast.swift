// Graphes du Dashboard : phrase du graphe 1 et prévision au prochain repas (graphe 2). Affichage seulement :
// aucune dose calculée ici n'est envoyée ni enregistrée.
import Foundation

enum ForecastSentence {
    /// Un point doit exister à moins de ce délai de « maintenant + 3 h ».
    static let targetTolerance: TimeInterval = 600
    /// La fourchette couvre les points de cette durée qui précède l'échéance.
    static let rangeWindow: TimeInterval = 1800

    /// « Dans 3 h : 142 mg/dL attendus (128 à 156). », ou nil si la prévision n'atteint pas l'échéance.
    static func inThreeHours(points: [GlucoseForecast.Point], now: Date, unit: GlucoseUnit) -> String? {
        let target = now.addingTimeInterval(Double(ForecastWindow.futureHours) * 3600)
        let valid = points.filter { $0.value.isFinite }
        guard let nearest = valid.min(by: { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }),
              abs(nearest.date.timeIntervalSince(target)) <= targetTolerance else { return nil }
        let near = valid.filter { $0.date <= target && $0.date >= target.addingTimeInterval(-rangeWindow) }
        let digits = unit.fractionDigits
        let low = (near.map(\.value).min() ?? nearest.value).fr(digits)
        let high = (near.map(\.value).max() ?? nearest.value).fr(digits)
        return "Dans \(ForecastWindow.futureHours) h : \(nearest.value.fr(digits)) \(unit.label) attendus (\(low) à \(high))."
    }
}

/// Un repas proposé dans le sélecteur du graphe 2.
struct NextMealChoice: Equatable, Identifiable {
    let moment: MealMoment
    let time: Date
    /// Glucides habituels, en g (0 : inconnus).
    let carbs: Double
    /// Dose habituelle prévue par Loop pour ce repas, en U ; nil sans dose connue.
    let plannedUnits: Double?
    var id: String { "\(moment.rawValue)-\(time.timeIntervalSinceReferenceDate)" }
}

/// Prévision de la glycémie sur 3 h après le repas choisi, avec et sans la dose habituelle.
struct NextMealForecast {
    struct Curves {
        /// Dose habituelle faite au repas.
        let withDose: [GlucoseForecast.Point]
        /// Aucune dose.
        let withoutDose: [GlucoseForecast.Point]
    }

    let meal: NextMealChoice
    /// Le repas tombe après la fin de la prévision : le trait entre la dernière prévision et le repas est un « ≈ ».
    let approximateGap: Bool
    /// nil : prévision, glucides ou courbe d'insuline manquants (afficher « — »).
    let curves: Curves?
    /// Dose habituelle en U ; nil si inconnue.
    let usualUnits: Double?
    /// Ratio glucides/insuline de l'heure du repas, en g/U.
    let carbRatio: Double
    /// Phrase prête à afficher sous le graphe.
    let sentence: String

    /// Pas des courbes, repris de la prévision sur mesure.
    static let step = CustomForecast.step
    /// Les repas sont cherchés sur cette durée à partir de maintenant : demain compris.
    static let searchDays = 2

    // MARK: Liste des repas

    /// Repas à choisir : le prochain passage de chaque repas principal, trié par heure. L'heure vient de
    /// l'habitude de Loop (`habits`), à défaut du réglage ou de l'habitude de Gluciprote (`MealSchedule`).
    /// Un repas attendu (`expected`) du même moment et du même jour apporte son heure (différé), ses glucides et
    /// ses doses ; un repas sauté n'est pas proposé.
    static func choices(habits: [PreBolusHabit], expected: [ExpectedMealInfo], meals: [Meal], settings: Settings,
                        now: Date, calendar: Calendar = .current) -> [NextMealChoice] {
        let today = calendar.startOfDay(for: now)
        var result: [NextMealChoice] = []
        for moment in MealSchedule.moments {
            let habit = habits.first { $0.mealMoment == moment }
            guard let minutes = habit?.minutes ?? MealSchedule.minutes(moment, settings: settings, meals: meals,
                                                                      now: now, calendar: calendar) else { continue }
            let info = expected.first { $0.mealMoment == moment }
            for offset in 0..<searchDays {
                guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                      let planned = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
                else { continue }
                let sameDay = info.map { calendar.isDate($0.start, inSameDayAs: planned) } ?? false
                let match = sameDay ? info : nil
                if match?.skipped == true { break }
                let time = match?.start ?? planned
                guard time > now else { continue }
                let carbs = match.map(\.carbs) ?? habit?.estimatedCarbs ?? 0
                let units = (match?.doses.reduce(0) { $0 + $1.units }).flatMap { $0 > 0 ? $0 : nil }
                result.append(NextMealChoice(moment: moment, time: time, carbs: carbs.isFinite ? max(carbs, 0) : 0,
                                             plannedUnits: units))
                break
            }
        }
        return result.sorted { $0.time < $1.time }
    }

    // MARK: Repas passé ou en cours

    /// Dernier repas principal dont l'heure est passée (aujourd'hui, à défaut hier), avec les mêmes heures que
    /// `choices` : habitude de Loop, sinon réglage ou habitude de Gluciprote. nil si aucune heure n'est connue.
    static func pastMeal(habits: [PreBolusHabit], meals: [Meal], settings: Settings, now: Date,
                         calendar: Calendar = .current) -> MealMoment? {
        let slots: [(moment: MealMoment, minutes: Int)] = MealSchedule.moments.compactMap { moment in
            let habit = habits.first { $0.mealMoment == moment }
            guard let minutes = habit?.minutes ?? MealSchedule.minutes(moment, settings: settings, meals: meals,
                                                                      now: now, calendar: calendar) else { return nil }
            return (moment, minutes)
        }
        return latestPast(slots: slots, now: now, calendar: calendar)
    }

    /// Cœur pur : parmi les repas (moment, minutes depuis minuit), celui dont l'heure est la plus récente et
    /// n'est pas après `now`, aujourd'hui puis hier.
    static func latestPast(slots: [(moment: MealMoment, minutes: Int)], now: Date, calendar: Calendar) -> MealMoment? {
        let today = calendar.startOfDay(for: now)
        var best: (moment: MealMoment, time: Date)?
        for offset in [0, -1] {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            for slot in slots {
                guard let time = calendar.date(bySettingHour: slot.minutes / 60, minute: slot.minutes % 60, second: 0, of: day),
                      time <= now else { continue }
                if best == nil || time > best!.time { best = (slot.moment, time) }
            }
            if best != nil { break }
        }
        return best?.moment
    }

    // MARK: Prévision du repas choisi

    /// - Parameter forecast: prévision de Loop depuis maintenant, dans l'unité affichée.
    static func make(meal: NextMealChoice, forecast: [GlucoseForecast.Point], settings: Settings,
                     calendar: Calendar = .current) -> NextMealForecast {
        let ratio = settings.carbRatio(at: meal.time, calendar: calendar)
        let units = meal.plannedUnits ?? (meal.carbs > 0 && ratio > 0 ? meal.carbs / ratio : nil)
        let points = forecast.filter { $0.value.isFinite }.sorted { $0.date < $1.date }
        let base = points.last { $0.date <= meal.time } ?? points.first
        let gap = (points.last?.date ?? .distantFuture) < meal.time
        var curves: Curves?
        if let base, meal.carbs > 0, units != nil {
            curves = makeCurves(meal: meal, base: base.value, units: units ?? 0, settings: settings)
        }
        return NextMealForecast(meal: meal, approximateGap: gap, curves: curves, usualUnits: units, carbRatio: ratio,
                                sentence: sentence(meal: meal, curves: curves, units: units, settings: settings,
                                                   calendar: calendar))
    }

    private static func makeCurves(meal: NextMealChoice, base: Double, units: Double, settings: Settings) -> Curves {
        let origin = meal.time.timeIntervalSinceReferenceDate
        let entry = CustomForecast.MealEntry(date: origin, carbs: meal.carbs, dinner: meal.moment == .dinner)
        let dose = CustomForecast.Dose(date: origin, units: units)
        let curve = { (t: TimeInterval) in settings.insulinCurve(at: Date(timeIntervalSinceReferenceDate: t)) }
        let unit = settings.glucoseUnit.fromMgdl
        let count = Int(Double(ForecastWindow.futureHours) * 3600 / step)
        func line(_ doses: [CustomForecast.Dose]) -> [GlucoseForecast.Point] {
            (0...count).map { index in
                let t = origin + Double(index) * step
                let delta = CustomForecast.effect(meals: [entry], doses: doses, at: t, curve: curve)
                let value = base + delta * unit
                return GlucoseForecast.Point(date: Date(timeIntervalSinceReferenceDate: t),
                                             value: min(max(value, CustomForecast.floor * unit), CustomForecast.ceiling * unit))
            }
        }
        return Curves(withDose: line([dose]), withoutDose: line([]))
    }

    private static func sentence(meal: NextMealChoice, curves: Curves?, units: Double?, settings: Settings,
                                 calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: meal.time)
        let clock = String(format: "%d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        var text = "\(meal.moment.label) vers \(clock)"
        if meal.carbs > 0 { text += ", environ \(meal.carbs.fr(0)) g" }
        text += ". "
        if let units { text += "Dose habituelle : \(units.fr(1)) U. " } else { text += "Dose habituelle : —. " }
        text += "Ratio de l'heure du repas : \(settings.carbRatioText(at: meal.time, calendar: calendar))."
        if let curves, let with = curves.withDose.last, let without = curves.withoutDose.last {
            let digits = settings.glucoseUnit.fractionDigits
            text += " 3 h après : \(with.value.fr(digits)) \(settings.glucoseUnit.label) avec la dose, "
                + "\(without.value.fr(digits)) sans dose."
        }
        return text
    }
}
