import Foundation

// Chiffres du rapport pour l'équipe médicale côté Loop (spec v98 2.3 et 2.4). Calcul pur : les mêmes chiffres que le
// bilan du jour (`DayReportBuilder`), découpés par origine, plus les données de la pompe et les trous de lecture.

/// D'où vient un bolus.
public enum BolusOrigin: String, Codable, CaseIterable, Sendable {
    case user, loopCorrection, autoMeal, announcedMeal
    /// Fait au PDM ou au stylo, déclaré dans Loop.
    case declared

    public func label(firstName: String) -> String {
        switch self {
        case .user: return firstName
        case .loopCorrection: return "Correction de Loop"
        case .autoMeal: return "Repas automatique"
        case .announcedMeal: return "Je mange"
        case .declared: return "PDM ou stylo"
        }
    }

    public var label: String { label(firstName: "Utilisateur") }
}

public struct CareReportDayFigures: Equatable, Sendable {
    public var day: Date
    public var bolusByOrigin: [BolusOrigin: Double]
    public var basalDelivered: Double
    public var basalScheduled: Double
    public var cuts: Int
    public var cutMinutes: Double
    public var pump: PumpDayTotals?
    public var discrepancies: Int
    public var corrections: Int
    public var announcedByType: [AnnouncedMealType: Int]
    public var aperos: Int

    public init(day: Date, bolusByOrigin: [BolusOrigin: Double], basalDelivered: Double, basalScheduled: Double,
                cuts: Int, cutMinutes: Double, pump: PumpDayTotals?, discrepancies: Int, corrections: Int,
                announcedByType: [AnnouncedMealType: Int], aperos: Int) {
        self.day = day
        self.bolusByOrigin = bolusByOrigin
        self.basalDelivered = basalDelivered
        self.basalScheduled = basalScheduled
        self.cuts = cuts
        self.cutMinutes = cutMinutes
        self.pump = pump
        self.discrepancies = discrepancies
        self.corrections = corrections
        self.announcedByType = announcedByType
        self.aperos = aperos
    }
}

public struct CareReportFigures: Equatable, Sendable {
    public var days: [CareReportDayFigures]
    public var cutsList: [(start: Date, end: Date?, reason: String)]
    public var discrepancyLines: [String]
    public var patchChanges: [Date]
    /// Raisons de fin de basale lisibles (occlusion, réservoir vide, maximum horaire...).
    public var pumpAlarmLines: [String]
    public var pilotPeriods: [PilotLog.Period]
    public var readGaps: [DateInterval]
    /// Plus de 30 min sans boucle.
    public var loopGaps: [DateInterval]
    public var limits: [String]

    public init(days: [CareReportDayFigures], cutsList: [(start: Date, end: Date?, reason: String)],
                discrepancyLines: [String], patchChanges: [Date], pumpAlarmLines: [String],
                pilotPeriods: [PilotLog.Period], readGaps: [DateInterval], loopGaps: [DateInterval], limits: [String]) {
        self.days = days
        self.cutsList = cutsList
        self.discrepancyLines = discrepancyLines
        self.patchChanges = patchChanges
        self.pumpAlarmLines = pumpAlarmLines
        self.pilotPeriods = pilotPeriods
        self.readGaps = readGaps
        self.loopGaps = loopGaps
        self.limits = limits
    }

    public static func == (a: CareReportFigures, b: CareReportFigures) -> Bool {
        a.days == b.days
            && a.cutsList.count == b.cutsList.count
            && zip(a.cutsList, b.cutsList).allSatisfy { $0.start == $1.start && $0.end == $1.end && $0.reason == $1.reason }
            && a.discrepancyLines == b.discrepancyLines && a.patchChanges == b.patchChanges
            && a.pumpAlarmLines == b.pumpAlarmLines && a.pilotPeriods == b.pilotPeriods
            && a.readGaps == b.readGaps && a.loopGaps == b.loopGaps && a.limits == b.limits
    }
}

public enum CareReportFiguresBuilder {
    /// Bolus de Loop et ligne du journal des actions ou d'une partie de repas : à moins de 2 min.
    static let originWindow: TimeInterval = 120
    /// Premier geste de « Je mange » : la dose part à moins de 15 min de l'annonce, du montant annoncé.
    static let firstGestureWindow: TimeInterval = 15 * 60
    static let firstGestureTolerance = 0.05
    /// Sans boucle au-delà de 30 min.
    public static let loopGapSeconds: TimeInterval = 30 * 60

    /// - Parameters:
    ///   - loopRuns: heures des boucles de Loop (facultatif) ; sans elles, aucune période sans boucle n'est listée.
    ///   - scheduledBasal: unités de basale programmées entre deux heures.
    public static func build(from: Date, to: Date, timeZone: TimeZone, insulin: [InsulinLogEntry], actions: [LoopAction],
                             announced: [AnnouncedMealEntry], cuts: [BasalCut], pilot: [PilotLog.Period],
                             pumpRecords: [PumpRecord], checks: [PumpCheckEntry], loopRuns: [Date] = [],
                             scheduledBasal: (Date, Date) -> Double) -> CareReportFigures {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let liveCuts = cuts.filter { $0.endReason != .cancelled }

        let visible = checks.filter { entry in
            guard entry.discrepancy.blocksCorrection, let id = entry.discrepancy.loopDoseID,
                  entry.appliedAt == nil, entry.resolvedByMatchAt == nil,
                  let newer = PumpCheckEntry.latestReading(for: id, in: checks) else { return true }
            return newer.discrepancy.blocksCorrection || newer.detectedAt < entry.detectedAt
        }
        var days: [CareReportDayFigures] = []
        var dayStart = calendar.startOfDay(for: from)
        while dayStart < to {
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
            let report = DayReportBuilder.build(dayStart: dayStart, now: to, timeZone: timeZone, entries: insulin,
                                                scheduledRate: { scheduledBasal($0, $0.addingTimeInterval(3_600)) },
                                                glucose: [])
            var byOrigin = Dictionary(uniqueKeysWithValues: BolusOrigin.allCases.map { ($0, 0.0) })
            for entry in countedBoluses(insulin, from: dayStart, to: report.until) {
                byOrigin[origin(of: entry, actions: actions, announced: announced), default: 0] += entry.units ?? 0
            }

            let dayCuts = liveCuts.filter { $0.start >= dayStart && $0.start < dayEnd }
            var cutMinutes = 0.0
            for cut in liveCuts {
                let end = cut.end ?? cut.latestEnd ?? report.until
                let low = max(cut.start, dayStart), high = min(end, report.until)
                if high > low { cutMinutes += high.timeIntervalSince(low) / 60 }
            }

            var pump: PumpDayTotals?
            if let totals = PumpStats.dayTotals(pumpRecords, days: [dayStart], timeZone: timeZone).first,
               totals.total > 0 || totals.pumpTotal != nil || totals.complete {
                pump = totals
            }
            let dayChecks = visible.filter {
                $0.discrepancy.start >= max(from, dayStart) && $0.discrepancy.start < min(to, dayEnd)
            }
            let corrected = dayChecks.filter { $0.status == .corrected || ($0.status == .confirmed && $0.appliedAt != nil) }

            let meals = announced.filter { $0.date >= dayStart && $0.date < dayEnd }
            var byType: [AnnouncedMealType: Int] = [:]
            for meal in meals { byType[meal.type, default: 0] += 1 }

            days.append(CareReportDayFigures(day: dayStart, bolusByOrigin: byOrigin, basalDelivered: report.basalDelivered,
                                             basalScheduled: report.basalScheduled, cuts: dayCuts.count,
                                             cutMinutes: cutMinutes, pump: pump, discrepancies: dayChecks.count,
                                             corrections: corrected.count, announcedByType: byType,
                                             aperos: meals.filter { $0.type == .apero }.count))
            dayStart = dayEnd
        }

        let cutsList = liveCuts.filter { $0.start < to && ($0.end ?? $0.latestEnd ?? to) > from }
            .sorted { $0.start < $1.start }
            .map { (start: $0.start, end: $0.end, reason: reasonText($0)) }

        let discrepancyLines = visible.filter { $0.discrepancy.start >= from && $0.discrepancy.start < to }
            .sorted { $0.discrepancy.start < $1.discrepancy.start }
            .map { "\(dayText($0.discrepancy.start, timeZone)) : \($0.displayNotice)" }

        let pilotPeriods = pilot.compactMap { period -> PilotLog.Period? in
            let low = max(period.start, from), high = min(period.end, to)
            return low < high ? PilotLog.Period(start: low, end: high, label: period.label) : nil
        }.sorted { $0.start < $1.start }

        let readGaps = PumpStats.gaps(pumpRecords).compactMap { gap -> DateInterval? in
            let low = max(gap.start, from), high = min(gap.end, to)
            return low < high ? DateInterval(start: low, end: high) : nil
        }

        let runs = loopRuns.filter { $0 >= from && $0 <= to }.sorted()
        let loopGaps = zip(runs, runs.dropFirst()).filter { $1.timeIntervalSince($0) > loopGapSeconds }
            .map { DateInterval(start: $0, end: $1) }

        var limits = PumpStats.missingLines
        if pumpRecords.isEmpty { limits.append("Pompe non lue sur la période") }
        if !readGaps.isEmpty { limits.append("Trous dans la lecture de la pompe : \(readGaps.count)") }
        if !loopGaps.isEmpty { limits.append("Périodes de plus de 30 min sans boucle : \(loopGaps.count)") }

        return CareReportFigures(days: days, cutsList: cutsList, discrepancyLines: discrepancyLines,
                                 patchChanges: patchChanges(pumpRecords, from: from, to: to),
                                 pumpAlarmLines: alarmLines(pumpRecords, from: from, to: to, timeZone: timeZone),
                                 pilotPeriods: pilotPeriods, readGaps: readGaps, loopGaps: loopGaps, limits: limits)
    }

    // MARK: - Origine des bolus

    /// Bolus comptés par le bilan du jour : réels, du jour, sans le doublon « déclaré + envoyé » (mêmes règles que
    /// `DayReportBuilder`, pour que la somme des origines soit `userBolusUnits + appBolusUnits`).
    static func countedBoluses(_ entries: [InsulinLogEntry], from dayStart: Date, to until: Date) -> [InsulinLogEntry] {
        let boluses = entries.filter { $0.injected && $0.kind == .bolus && $0.date >= dayStart && $0.date < until
            && ($0.units ?? 0) > 0 }.sorted { $0.date < $1.date }
        return boluses.filter { entry in
            guard entry.declared else { return true }
            let twin = boluses.contains { other in
                !other.declared && abs(other.date.timeIntervalSince(entry.date)) < DayReportBuilder.duplicateWindow
                    && abs((other.units ?? 0) - (entry.units ?? 0)) < 0.01
            }
            return !twin
        }
    }

    /// Ligne déclarée : PDM ou stylo. Dose de repas de Loop ou partie automatique d'un repas annoncé (à moins de
    /// 2 min) : repas automatique. Partie de l'écran Bolus ou premier geste d'un « Je mange » : « Je mange ».
    /// Envoyé par Loop de lui-même : correction de Loop. Le reste : la personne.
    public static func origin(of entry: InsulinLogEntry, actions: [LoopAction], announced: [AnnouncedMealEntry]) -> BolusOrigin {
        if entry.declared { return .declared }
        let near: (Date) -> Bool = { abs($0.timeIntervalSince(entry.date)) < originWindow }
        let parts = announced.flatMap { $0.parts ?? [] }
        if actions.contains(where: { $0.kind == .mealDose && near($0.date) })
            || parts.contains(where: { $0.automatic && near($0.date) }) {
            return .autoMeal
        }
        if parts.contains(where: { !$0.automatic && near($0.date) }) { return .announcedMeal }
        let units = entry.units ?? 0
        let firstGesture = announced.contains { meal in
            guard let sent = meal.sentFirst, sent > 0 else { return false }
            let delay = entry.date.timeIntervalSince(meal.date)
            return delay >= -originWindow && delay <= firstGestureWindow && abs(sent - units) <= firstGestureTolerance
        }
        if firstGesture && !entry.automatic { return .announcedMeal }
        return entry.automatic ? .loopCorrection : .user
    }

    // MARK: - Textes et événements

    private static func reasonText(_ cut: BasalCut) -> String {
        let kind: String
        switch cut.kind {
        case .declaration: kind = "Coupure déclarée"
        case .simulatedOrder: kind = "Ordre de couper"
        case .pumpCommand: kind = "Suspension de la pompe"
        case .zeroTempBasal: kind = "Basale suspendue (à 0)"
        }
        let end: String
        switch cut.endReason {
        case .planned: end = "fin de la durée choisie"
        case .resumed: end = "reprise demandée"
        case .limit: end = "fin d'office à 4 h"
        case .cancelled: end = "annulée"
        case nil: end = "en cours"
        }
        return "\(kind) · \(end)"
    }

    private static func dayText(_ date: Date, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "d MMMM"
        return formatter.string(from: date)
    }

    /// Un changement de patch = le premier enregistrement d'un patch qui n'est pas le premier de la liste.
    private static func patchChanges(_ records: [PumpRecord], from: Date, to: Date) -> [Date] {
        var firstSeen: [Int: Date] = [:]
        for record in records {
            let offset = record.clockOffset ?? 0
            let start = (record.bolus?.start ?? record.basal?.start ?? record.readAt).addingTimeInterval(-offset)
            firstSeen[record.patchId] = min(firstSeen[record.patchId] ?? start, start)
        }
        return firstSeen.values.sorted().dropFirst().filter { $0 >= from && $0 < to }
    }

    private static func alarmLines(_ records: [PumpRecord], from: Date, to: Date, timeZone: TimeZone) -> [String] {
        records.compactMap { record -> (Date, String)? in
            guard let basal = record.basal, basal.endedByPumpStop else { return nil }
            let end = basal.end.addingTimeInterval(-(record.clockOffset ?? 0))
            guard end >= from, end < to else { return nil }
            return (end, "\(dayText(end, timeZone)) à \(PumpCheckPolicy.hour(end, timeZone)) : \(PumpStats.reasonLabel(basal.endReason))")
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }
}
