import Foundation

/// Une page de courbes par jour du rapport pour l'équipe médicale (v98, spec 2.5) : préparation pure des séries de
/// chacun des cinq panneaux (glycémie, basale, bolus, glucides, pilotage), sur le même axe de 24 h. Le dessin est dans
/// `DayPanelsPage`. Sans données de Loop pour le jour, seuls la glycémie et les repas saisis sont remplis.
struct DayPanels: Equatable {
    /// Un palier de basale (U/h).
    struct Step: Equatable {
        enum Kind: Equatable { case scheduled, temp, cut, suspended }
        let start: Date
        let end: Date
        let rate: Double
        let kind: Kind
        /// Confirmé par la pompe : trait sous l'aplat.
        let confirmed: Bool
    }

    /// Un bolus : barre colorée par origine, marque de la pompe.
    struct Bar: Equatable {
        enum Mark: Equatable { case confirmed, discrepancy }
        let date: Date
        let units: Double
        let origin: CareBolusOrigin
        let mark: Mark?
    }

    /// Glucides : saisis, annoncés par « Je mange », détectés par Loop.
    struct CarbMark: Equatable {
        enum Kind: Equatable { case entered, announced, detected }
        let date: Date
        let kind: Kind
        /// Grammes, quand on les connaît (saisis, détectés).
        let grams: Double?
    }

    /// Bande du pilotage (« Fermée · Gluciprote », « PDM »...).
    struct Band: Equatable {
        let start: Date
        let end: Date
        let label: String
    }

    let day: Date
    /// Segments de la courbe du capteur : un trou de plus de 20 min coupe la ligne.
    let glucose: [[MedicalExport.Charts.Point]]
    /// Prévisions de Loop (2 h) notées à ±5 min d'un bolus ou 30 min avant une hypo.
    let forecasts: [[MedicalExport.Charts.Point]]
    let scheduledBasal: [Step]
    let deliveredBasal: [Step]
    let boluses: [Bar]
    let carbs: [CarbMark]
    let bands: [Band]
    /// 0 h à 6 h.
    let night: DateInterval
    /// Les données de Loop de ce jour existent (sinon les panneaux b, c et e restent vides).
    let hasLoopDetail: Bool

    static let gapSeconds: TimeInterval = 20 * 60
    static let forecastTolerance: TimeInterval = 5 * 60
    static let forecastHours: TimeInterval = 2 * 3600
    /// Au-delà de 93 jours (3 mois), seuls les jours avec événement sont retenus par défaut.
    static let allDaysLimit = 93

    /// Décision de conception : tous les jours jusqu'à 93 jours, au-delà seulement les jours avec hypo
    /// ou passage au-dessus de 250.
    static func defaultOnlyEventful(periodDays: Int) -> Bool { periodDays > allDaysLimit }

    /// Les jours qui auront une page : tous, ou ceux avec une mesure sous 70 ou au-dessus de 250.
    static func selectedDays(interval: DateInterval, readings: [GlucoseReading], onlyEventful: Bool,
                             calendar: Calendar = .current) -> [Date] {
        var eventful = Set<Date>()
        for reading in readings where interval.contains(reading.date) && reading.source.isSensor
            && (reading.mgdl < 70 || reading.mgdl > 250) {
            eventful.insert(calendar.startOfDay(for: reading.date))
        }
        var days: [Date] = []
        var day = calendar.startOfDay(for: interval.start)
        while day < interval.end {
            if !onlyEventful || eventful.contains(day) { days.append(day) }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return days
    }

    static func make(day: Date, readings: [GlucoseReading], meals: [Meal], loop: CareReportLoopDayDetail?,
                     forecasts: [ForecastComparison.Sample], calendar: Calendar = .current) -> DayPanels {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let range = DateInterval(start: start, end: end)

        // a. Glycémie : segments.
        let sensor = readings.filter { $0.source.isSensor && $0.date >= start && $0.date < end }.sorted { $0.date < $1.date }
        var segments: [[MedicalExport.Charts.Point]] = []
        var last: Date?
        for reading in sensor {
            let point = MedicalExport.Charts.Point(date: reading.date, value: reading.mgdl)
            if let last, reading.date.timeIntervalSince(last) <= gapSeconds, !segments.isEmpty {
                segments[segments.count - 1].append(point)
            } else {
                segments.append([point])
            }
            last = reading.date
        }

        // Prévisions : seulement avec les données de Loop du jour, aux bolus et 30 min avant chaque hypo.
        var curves: [[MedicalExport.Charts.Point]] = []
        if let loop {
            var targets = loop.boluses.map(\.date)
            var previous: GlucoseReading?
            for reading in sensor {
                let startsHypo = reading.mgdl < 70 && (previous.map { $0.mgdl >= 70 || reading.date.timeIntervalSince($0.date) > gapSeconds } ?? true)
                if startsHypo { targets.append(reading.date.addingTimeInterval(-30 * 60)) }
                previous = reading
            }
            let loopSamples = forecasts.filter { $0.source == .loop }
            var used = Set<Date>()
            for target in targets.sorted() {
                guard let sample = loopSamples.filter({ abs($0.date.timeIntervalSince(target)) <= forecastTolerance })
                    .min(by: { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }),
                      used.insert(sample.date).inserted else { continue }
                var curve = [MedicalExport.Charts.Point(date: sample.date, value: sample.start)]
                for minutes in sample.predicted.keys.sorted() where Double(minutes) * 60 <= forecastHours {
                    if let value = sample.predicted[minutes] {
                        curve.append(MedicalExport.Charts.Point(date: sample.date.addingTimeInterval(Double(minutes) * 60), value: value))
                    }
                }
                if curve.count > 1 { curves.append(curve) }
            }
        }

        // Basale, bolus, pilotage : coupés aux bornes du jour.
        func clip(_ a: Date, _ b: Date) -> (Date, Date)? {
            let low = max(a, start), high = min(b, end)
            return low < high ? (low, high) : nil
        }
        let scheduled: [Step] = (loop?.scheduledBasal ?? []).compactMap { step in
            clip(step.start, step.end).map { Step(start: $0.0, end: $0.1, rate: step.rate, kind: .scheduled, confirmed: false) }
        }
        let delivered: [Step] = (loop?.deliveredBasal ?? []).compactMap { step in
            guard let (a, b) = clip(step.start, step.end) else { return nil }
            let kind: Step.Kind
            switch step.kind {
            case .scheduled: kind = .scheduled
            case .temp: kind = .temp
            case .cut: kind = .cut
            case .suspended: kind = .suspended
            }
            return Step(start: a, end: b, rate: step.rate, kind: kind, confirmed: step.pumpConfirmed)
        }
        let bars: [Bar] = (loop?.boluses ?? []).filter { range.contains($0.date) }.map { bolus in
            let mark: Bar.Mark?
            switch bolus.mark {
            case .confirmed: mark = .confirmed
            case .discrepancy: mark = .discrepancy
            case nil: mark = nil
            }
            return Bar(date: bolus.date, units: bolus.units, origin: bolus.origin, mark: mark)
        }

        // d. Glucides : saisis, annoncés, détectés.
        var marks = meals.filter { range.contains($0.date) && $0.carbs > 0 }.map { CarbMark(date: $0.date, kind: .entered, grams: $0.carbs) }
        marks += (loop?.announcedCarbs ?? []).filter { range.contains($0.0) }.map { CarbMark(date: $0.0, kind: .announced, grams: nil) }
        marks += (loop?.detectedCarbs ?? []).filter { range.contains($0.0) }.map { CarbMark(date: $0.0, kind: .detected, grams: $0.1) }
        marks.sort { $0.date < $1.date }

        let bands: [Band] = (loop?.pilotBands ?? []).compactMap { band in
            clip(band.start, band.end).map { Band(start: $0.0, end: $0.1, label: band.label) }
        }
        let night = loop?.night ?? DateInterval(start: start, end: start.addingTimeInterval(6 * 3600))
        return DayPanels(day: start, glucose: segments, forecasts: curves, scheduledBasal: scheduled, deliveredBasal: delivered,
                         boluses: bars, carbs: marks, bands: bands, night: night, hasLoopDetail: loop != nil)
    }
}
