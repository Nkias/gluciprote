import Foundation

// Données d'une journée détaillée du rapport (spec v98 2.5) : basale programmée et délivrée en aplats, bolus par origine
// avec leur marque de la pompe, repas, bandes de pilotage. Tout est coupé aux bornes du jour local. Calcul pur.

public struct BasalStep: Equatable, Sendable {
    public var start: Date
    public var end: Date
    /// U/h.
    public var rate: Double

    public init(start: Date, end: Date, rate: Double) {
        self.start = start
        self.end = end
        self.rate = rate
    }
}

public struct DeliveredBasalStep: Equatable, Sendable {
    public enum Kind: Sendable { case scheduled, temp, cut, suspended }

    public var start: Date
    public var end: Date
    public var rate: Double
    public var kind: Kind
    /// Un segment de la pompe de cet intervalle concorde avec ce que Loop comptait.
    public var pumpConfirmed: Bool

    public init(start: Date, end: Date, rate: Double, kind: Kind, pumpConfirmed: Bool = false) {
        self.start = start
        self.end = end
        self.rate = rate
        self.kind = kind
        self.pumpConfirmed = pumpConfirmed
    }
}

public struct DayBolus: Equatable, Sendable {
    public enum Mark: Sendable { case confirmed, discrepancy }

    public var date: Date
    public var units: Double
    public var origin: BolusOrigin
    /// nil : pompe pas lue sur ce moment, ou dose saisie à la main.
    public var mark: Mark?

    public init(date: Date, units: Double, origin: BolusOrigin, mark: Mark?) {
        self.date = date
        self.units = units
        self.origin = origin
        self.mark = mark
    }
}

public struct CareDayData: Equatable, Sendable {
    public var day: Date
    public var scheduledBasal: [BasalStep]
    public var deliveredBasal: [DeliveredBasalStep]
    public var boluses: [DayBolus]
    public var announcedCarbs: [(Date, AnnouncedMealType)]
    public var detectedCarbs: [(Date, Double)]
    /// « Fermée · Gluciprote », « PDM »...
    public var pilotBands: [(start: Date, end: Date, label: String)]
    /// 0 h à 6 h.
    public var night: DateInterval

    public init(day: Date, scheduledBasal: [BasalStep], deliveredBasal: [DeliveredBasalStep], boluses: [DayBolus],
                announcedCarbs: [(Date, AnnouncedMealType)], detectedCarbs: [(Date, Double)],
                pilotBands: [(start: Date, end: Date, label: String)], night: DateInterval) {
        self.day = day
        self.scheduledBasal = scheduledBasal
        self.deliveredBasal = deliveredBasal
        self.boluses = boluses
        self.announcedCarbs = announcedCarbs
        self.detectedCarbs = detectedCarbs
        self.pilotBands = pilotBands
        self.night = night
    }

    public static func == (a: CareDayData, b: CareDayData) -> Bool {
        a.day == b.day && a.scheduledBasal == b.scheduledBasal && a.deliveredBasal == b.deliveredBasal
            && a.boluses == b.boluses && a.night == b.night
            && a.announcedCarbs.count == b.announcedCarbs.count
            && zip(a.announcedCarbs, b.announcedCarbs).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            && a.detectedCarbs.count == b.detectedCarbs.count
            && zip(a.detectedCarbs, b.detectedCarbs).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            && a.pilotBands.count == b.pilotBands.count
            && zip(a.pilotBands, b.pilotBands).allSatisfy { $0.start == $1.start && $0.end == $1.end && $0.label == $1.label }
    }
}

public enum CareDayDataBuilder {
    private static let epsilon = 1e-9

    /// - Parameters:
    ///   - now: fin du calcul pour un jour en cours (par défaut, le jour entier).
    ///   - scheduledBasal: débit programmé (U/h) à une heure donnée.
    public static func day(_ day: Date, timeZone: TimeZone, insulin: [InsulinLogEntry], actions: [LoopAction],
                           announced: [AnnouncedMealEntry], cuts: [BasalCut], pilot: [PilotLog.Period],
                           pumpRecords: [PumpRecord], checks: [PumpCheckEntry], detections: [MealDetection],
                           now: Date? = nil, scheduledBasal: (Date) -> Double) -> CareDayData {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let dayStart = calendar.startOfDay(for: day)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
        let until = min(now ?? dayEnd, dayEnd)
        let nightEnd = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: dayStart) ?? dayStart.addingTimeInterval(6 * 3_600)

        // MARK: Basale

        let basalEntries = insulin.filter { $0.injected && $0.kind != .bolus }.sorted { $0.date < $1.date }
        let liveCuts = cuts.filter { $0.endReason != .cancelled }
        var scheduledSteps: [BasalStep] = []
        var delivered: [DeliveredBasalStep] = []
        var t = dayStart
        while t < until {
            let stepEnd = min(t.addingTimeInterval(DayReportBuilder.step), until)
            let planned = scheduledBasal(t)
            scheduledSteps.append(BasalStep(start: t, end: stepEnd, rate: planned))
            let cutActive = liveCuts.contains { $0.start <= t && t < ($0.end ?? $0.latestEnd ?? .distantFuture) }
            if let running = basalEntries.last(where: { $0.date <= t && ($0.end ?? $0.date) > t }) {
                let rate = running.kind == .suspend ? 0 : (running.rate ?? planned)
                let kind: DeliveredBasalStep.Kind
                if cutActive && (running.kind == .suspend || rate == 0) { kind = .cut }
                else if running.kind == .suspend { kind = .suspended }
                else { kind = .temp }
                delivered.append(DeliveredBasalStep(start: t, end: stepEnd, rate: rate, kind: kind))
            } else {
                delivered.append(DeliveredBasalStep(start: t, end: stepEnd, rate: planned, kind: .scheduled))
            }
            t = t.addingTimeInterval(DayReportBuilder.step)
        }
        let mergedScheduled = merge(scheduledSteps)
        let base = merge(delivered)
        let confirmed = confirmedIntervals(pumpRecords, basal: base, from: dayStart, until: until)
        let deliveredSteps = merge(split(base, at: confirmed))

        // MARK: Bolus

        let counted = CareReportFiguresBuilder.countedBoluses(insulin, from: dayStart, to: until)
        let marks = bolusMarks(insulin: insulin, pumpRecords: pumpRecords, checks: checks)
        let boluses = counted.map { entry in
            DayBolus(date: entry.date, units: entry.units ?? 0,
                     origin: CareReportFiguresBuilder.origin(of: entry, actions: actions, announced: announced),
                     mark: marks[entry.id])
        }

        // MARK: Repas et pilotage

        let meals = announced.filter { $0.date >= dayStart && $0.date < dayEnd }.sorted { $0.date < $1.date }
            .map { ($0.date, $0.type) }
        let detected: [(Date, Double)] = detections.filter { $0.estimatedStart >= dayStart && $0.estimatedStart < dayEnd }
            .sorted { $0.estimatedStart < $1.estimatedStart }
            .compactMap { detection in (detection.revisedCarbs ?? detection.carbs).map { (detection.estimatedStart, $0) } }
        let bands = pilot.compactMap { period -> (start: Date, end: Date, label: String)? in
            let low = max(period.start, dayStart), high = min(period.end, dayEnd)
            return low < high ? (start: low, end: high, label: period.label) : nil
        }.sorted { $0.start < $1.start }

        return CareDayData(day: dayStart, scheduledBasal: mergedScheduled, deliveredBasal: deliveredSteps, boluses: boluses,
                           announcedCarbs: meals, detectedCarbs: detected, pilotBands: bands,
                           night: DateInterval(start: dayStart, end: max(dayStart, nightEnd)))
    }

    /// « Jours avec hypo ou > 250 » : les jours où la glycémie est passée sous 70 ou au-dessus de 250.
    public static func selectedDays(_ days: [Date], glucose: [(Date, Double)], onlyEventful: Bool,
                                    timeZone: TimeZone = .current) -> [Date] {
        let sorted = days.sorted()
        guard onlyEventful else { return sorted }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return sorted.filter { day in
            let start = calendar.startOfDay(for: day)
            let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
            return glucose.contains { $0.0 >= start && $0.0 < end && $0.1.isFinite && ($0.1 < 70 || $0.1 > 250) }
        }
    }

    // MARK: - Aplats

    private static func merge(_ steps: [BasalStep]) -> [BasalStep] {
        var result: [BasalStep] = []
        for step in steps {
            if let last = result.last, last.end == step.start, abs(last.rate - step.rate) < epsilon {
                result[result.count - 1].end = step.end
            } else {
                result.append(step)
            }
        }
        return result
    }

    private static func merge(_ steps: [DeliveredBasalStep]) -> [DeliveredBasalStep] {
        var result: [DeliveredBasalStep] = []
        for step in steps {
            if let last = result.last, last.end == step.start, abs(last.rate - step.rate) < epsilon,
               last.kind == step.kind, last.pumpConfirmed == step.pumpConfirmed {
                result[result.count - 1].end = step.end
            } else {
                result.append(step)
            }
        }
        return result
    }

    /// Segments de la pompe qui concordent avec ce que Loop comptait (comparaison de `PumpCheck`, un segment à la fois).
    private static func confirmedIntervals(_ records: [PumpRecord], basal: [DeliveredBasalStep], from: Date,
                                           until: Date) -> [DateInterval] {
        let facts: [LoopDoseFact] = basal.enumerated().map { index, step in
            let kind: LoopDoseFact.Kind
            switch step.kind {
            case .scheduled: kind = .basal
            case .temp: kind = .tempBasal
            case .cut, .suspended: kind = .suspend
            }
            return LoopDoseFact(id: "step-\(index)", kind: kind, start: step.start, end: step.end, units: nil,
                                rate: step.rate, automatic: false, manual: false, isPumpCorrection: false)
        }
        var result: [DateInterval] = []
        for record in records {
            guard let segment = record.basal else { continue }
            let shift = record.clockOffset ?? 0
            let start = max(segment.start.addingTimeInterval(-shift), from)
            let end = min(segment.end.addingTimeInterval(-shift), until)
            guard end > start else { continue }
            let check = PumpCheck.compare(records: [record], doses: facts, coveredUntil: until)
            if !check.matchedPatches.isEmpty && check.discrepancies.isEmpty {
                result.append(DateInterval(start: start, end: end))
            }
        }
        return result
    }

    /// Coupe les aplats aux bornes des segments confirmés et marque ceux qui sont dedans.
    private static func split(_ steps: [DeliveredBasalStep], at intervals: [DateInterval]) -> [DeliveredBasalStep] {
        guard !intervals.isEmpty else { return steps }
        let bounds = Set(intervals.flatMap { [$0.start, $0.end] })
        var result: [DeliveredBasalStep] = []
        for step in steps {
            let cuts = bounds.filter { $0 > step.start && $0 < step.end }.sorted()
            let points = [step.start] + cuts + [step.end]
            for (low, high) in zip(points, points.dropFirst()) {
                var piece = step
                piece.start = low
                piece.end = high
                piece.pumpConfirmed = intervals.contains { $0.start <= low && high <= $0.end }
                result.append(piece)
            }
        }
        return result
    }

    // MARK: - Marques des bolus

    /// Marque par bolus : confirmé (écart < 0,1 U), écart, ou rien (pompe pas lue sur ce moment, dose saisie à la main).
    private static func bolusMarks(insulin: [InsulinLogEntry], pumpRecords: [PumpRecord],
                                   checks: [PumpCheckEntry]) -> [String: DayBolus.Mark] {
        var marks: [String: DayBolus.Mark] = [:]
        if let covered = pumpRecords.map(\.readAt).max() {
            let facts = insulin.filter { $0.injected && $0.kind == .bolus && ($0.units ?? 0) > 0 }.map { entry in
                LoopDoseFact(id: entry.id, kind: .bolus, start: entry.date,
                             end: entry.date.addingTimeInterval((entry.units ?? 0) / PumpStats.bolusRate * 60), units: entry.units,
                             rate: nil, automatic: entry.automatic, manual: entry.declared, isPumpCorrection: false)
            }
            let result = PumpCheck.compare(records: pumpRecords, doses: facts, coveredUntil: covered)
            for id in result.concordant { marks[id] = .confirmed }
            for discrepancy in result.discrepancies { if let id = discrepancy.loopDoseID { marks[id] = .discrepancy } }
        }
        // Une fausse alerte close (ligne de pompe retrouvée) ne marque plus le bolus « écart ».
        for check in checks where check.status != .undone && check.resolvedByMatchAt == nil {
            if let id = check.discrepancy.loopDoseID { marks[id] = .discrepancy }
        }
        return marks
    }
}
