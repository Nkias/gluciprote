import Foundation

/// Chiffres du Bilan du Dashboard pour une période. Une valeur inconnue vaut nil, jamais 0.
struct DashboardSummary: Equatable {
    /// Jours minimum de mesures pour afficher un GMI.
    static let gmiMinimumDays = 14

    struct Insulin: Equatable {
        /// Total du jour (Jour) ou moyenne par jour (autres périodes), en unités.
        let units: Double
        let bolusShare: Double
        let basalShare: Double?
        /// true : moyenne par jour ; false : total du jour.
        let isDailyAverage: Bool
    }

    /// Temps par zone en %, ordre MedicalExport.zones : < 54, 54 à 70, 70 à 180, 180 à 250, > 250.
    let zones: [Double]?
    let timeInRange: Double?
    let meanMgdl: Double?
    let hypoCount: Int?
    let gmi: Double?
    let insulin: Insulin?
    let carbs: Double?
    let mealCount: Int

    static func make(period: DashboardPeriod, now: Date, calendar: Calendar, glucose: [GlucoseReading],
                     deliveries: [InsulinDelivery], meals: [Meal], settings: Settings) -> DashboardSummary {
        let interval = period.interval(now: now, calendar: calendar)
        let readings = settings.trustedReadings(glucose)
            .filter { $0.source.isSensor && interval.contains($0.date) }.sorted { $0.date < $1.date }
        let periodMeals = meals.filter { interval.contains($0.date) }
        let periodDeliveries = deliveries.filter { interval.contains($0.start) }
        let values = readings.map(\.mgdl)
        let zones = values.isEmpty ? nil : MedicalExport.zones(values)
        let mean = values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        let dataDays = Set(readings.map { calendar.startOfDay(for: $0.date) }).count
        let hypos = values.isEmpty ? nil
            : MedicalReport.episodeList(readings, meals: periodMeals, calendar: calendar, low: true) { $0 < MedicalReport.hypoMgdl }.count
        return DashboardSummary(
            zones: zones, timeInRange: zones?[2], meanMgdl: mean, hypoCount: hypos,
            gmi: gmi(mean: mean, dataDays: dataDays),
            insulin: insulin(period: period, deliveries: periodDeliveries, meals: periodMeals, calendar: calendar),
            carbs: periodMeals.isEmpty ? nil : periodMeals.reduce(0) { $0 + $1.carbs },
            mealCount: periodMeals.count)
    }

    /// Temps dans la cible (en %) de la journée de `now`, de minuit à `now` : même calcul que le Bilan · Jour
    /// (zone « dans la cible » de `MedicalExport.zones`). nil sans mesure du capteur.
    static func dayTimeInRange(now: Date, calendar: Calendar, glucose: [GlucoseReading],
                               excluding suspect: [DateInterval] = []) -> Double? {
        let interval = DashboardPeriod.day.interval(now: now, calendar: calendar)
        let values = SensorDoubt.trusted(glucose, excluding: suspect).filter { $0.source.isSensor && interval.contains($0.date) }.map(\.mgdl)
        return values.isEmpty ? nil : MedicalExport.zones(values)[2]
    }

    private static func gmi(mean: Double?, dataDays: Int) -> Double? {
        guard let mean, dataDays >= gmiMinimumDays else { return nil }
        return 3.31 + 0.02392 * mean
    }

    private static func insulin(period: DashboardPeriod, deliveries: [InsulinDelivery], meals: [Meal],
                                calendar: Calendar) -> Insulin? {
        let days = MedicalExport.insulinDays(deliveries, meals: meals, calendar: calendar)
        guard !days.isEmpty else { return nil }
        let bolus = days.reduce(0) { $0 + $1.bolus }
        let basal = days.reduce(0) { $0 + $1.basal }
        let total = bolus + basal
        guard total > 0 else { return nil }
        let divisor = period == .day ? 1 : Double(period.dayCount)
        // Sans dose de Loop, seuls les bolus saisis sont connus : la part basale est inconnue.
        let basalKnown = !deliveries.isEmpty
        return Insulin(units: total / divisor, bolusShare: bolus / total * 100,
                       basalShare: basalKnown ? basal / total * 100 : nil, isDailyAverage: period != .day)
    }
}
