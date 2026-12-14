import Foundation

// Agrégation pure de l'historique de la pompe pour les statistiques (spec v98, partie 2).
// Les heures de la pompe sont ramenées à l'horloge de l'iPhone par le décalage noté dans chaque enregistrement.

public struct PumpBolusLine: Equatable, Sendable {
    public var start: Date
    public var programmed: Double
    public var delivered: Double
    public var typeLabel: String
    public var wizard: Bool
    /// Délivré < programmé − 0,025 U (pas de code « interrompu » dans l'historique).
    public var interrupted: Bool
    /// Début + délivré ÷ 1,5 U/min : estimée, la pompe n'enregistre pas l'heure de fin.
    public var estimatedEnd: Date
}

public struct PumpBasalLine: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var rate: Double
    public var delivered: Double
    public var reasonLabel: String
    public var isTemp: Bool
}

public struct PumpDayTotals: Equatable, Sendable {
    public var day: Date
    public var bolus: Double
    public var basal: Double
    public var total: Double
    /// Total du jour rapporté par la pompe elle-même, quand l'enregistrement a été lu.
    public var pumpTotal: Double?
    /// Journée entièrement lue : au moins un enregistrement, aucun numéro manquant, lecture faite après minuit.
    public var complete: Bool
}

public struct PumpDaySummary: Equatable, Sendable {
    public var day: Date
    public var totals: PumpDayTotals
    public var bolusCount: Int
    /// Segments de basale terminés par un arrêt ou une suspension de la pompe.
    public var stops: [PumpBasalLine]
}

public enum PumpStats {
    /// Vitesse de délivrance d'un bolus, pour estimer son heure de fin.
    static let bolusRate = 1.5
    static let interruptedMargin = 0.025

    /// Ce que la pompe ne permet pas encore de lire, à afficher tel quel.
    public static let missingLines = ["Alarmes : non décodées",
                                      "Heure de fin des bolus : estimée (1,5 U/min)",
                                      "Changements de profil : non décodés"]

    // MARK: - Lignes

    public static func bolusLines(_ records: [PumpRecord], from: Date, to: Date) -> [PumpBolusLine] {
        records.compactMap { record -> PumpBolusLine? in
            guard let bolus = record.bolus else { return nil }
            let start = adjusted(bolus.start, record)
            guard start >= from, start < to else { return nil }
            let programmed = bolus.programmed + bolus.extendedProgrammed
            let delivered = bolus.delivered + bolus.extendedDelivered
            var seconds = delivered / bolusRate * 60
            if bolus.extendedMinutes > 0 { seconds = max(seconds, bolus.extendedMinutes * 60) }
            return PumpBolusLine(start: start, programmed: programmed, delivered: delivered,
                                 typeLabel: bolusTypeLabel(bolus.bolusType), wizard: bolus.wizard,
                                 interrupted: delivered < programmed - interruptedMargin,
                                 estimatedEnd: start.addingTimeInterval(seconds))
        }.sorted { $0.start < $1.start }
    }

    public static func basalLines(_ records: [PumpRecord], from: Date, to: Date) -> [PumpBasalLine] {
        records.compactMap { record -> PumpBasalLine? in
            guard let basal = record.basal else { return nil }
            let start = adjusted(basal.start, record), end = adjusted(basal.end, record)
            guard end > from, start < to else { return nil }
            return PumpBasalLine(start: start, end: end, rate: basal.rate, delivered: basal.delivered,
                                 reasonLabel: reasonLabel(basal.endReason), isTemp: basal.isTemp)
        }.sorted { $0.start < $1.start }
    }

    // MARK: - Jours

    public static func dayTotals(_ records: [PumpRecord], days: [Date], timeZone: TimeZone) -> [PumpDayTotals] {
        let calendar = Self.calendar(timeZone)
        let gapList = gaps(records)
        let lastRead = records.map(\.readAt).max()
        return days.map { rawDay in
            let day = calendar.startOfDay(for: rawDay)
            let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            let interval = DateInterval(start: day, end: next)

            var bolus = 0.0, basal = 0.0
            var hasRecord = false
            var pumpTotal: (minutes: Int, total: Double)?
            for record in records {
                if let b = record.bolus {
                    let start = adjusted(b.start, record)
                    if start >= day, start < next {
                        bolus += b.delivered + b.extendedDelivered
                        hasRecord = true
                    }
                }
                if let s = record.basal {
                    let start = adjusted(s.start, record), end = adjusted(s.end, record)
                    let low = max(start, day), high = min(end, next)
                    if high > low {
                        let span = end.timeIntervalSince(start)
                        basal += span > 0 ? s.delivered * high.timeIntervalSince(low) / span : s.delivered
                        hasRecord = true
                    }
                }
                if let t = record.dailyTotal, t.date >= day, t.date < next {
                    hasRecord = true
                    if pumpTotal == nil || t.minutes > pumpTotal!.minutes { pumpTotal = (t.minutes, t.total) }
                }
            }
            let holed = gapList.contains { $0.intersects(interval) && $0.duration > 0 && $0.end > day && $0.start < next }
            let read = lastRead.map { $0 >= next } ?? false
            return PumpDayTotals(day: day, bolus: bolus, basal: basal, total: bolus + basal, pumpTotal: pumpTotal?.total,
                                 complete: hasRecord && !holed && read)
        }
    }

    public static func daySummaries(_ records: [PumpRecord], days: [Date], timeZone: TimeZone) -> [PumpDaySummary] {
        let calendar = Self.calendar(timeZone)
        return dayTotals(records, days: days, timeZone: timeZone).map { totals in
            let next = calendar.date(byAdding: .day, value: 1, to: totals.day) ?? totals.day.addingTimeInterval(86_400)
            let count = bolusLines(records, from: totals.day, to: next).count
            let stops = records.compactMap { record -> PumpBasalLine? in
                guard let basal = record.basal, basal.endedByPumpStop else { return nil }
                let start = adjusted(basal.start, record)
                guard start >= totals.day, start < next else { return nil }
                return PumpBasalLine(start: start, end: adjusted(basal.end, record), rate: basal.rate,
                                     delivered: basal.delivered, reasonLabel: reasonLabel(basal.endReason),
                                     isTemp: basal.isTemp)
            }.sorted { $0.start < $1.start }
            return PumpDaySummary(day: totals.day, totals: totals, bolusCount: count, stops: stops)
        }
    }

    /// Périodes où des numéros de séquence manquent (un trou entre deux enregistrements d'un même patch).
    public static func gaps(_ records: [PumpRecord]) -> [DateInterval] {
        var result: [DateInterval] = []
        let byPatch = Dictionary(grouping: records, by: \.patchId)
        for patch in byPatch.keys.sorted() {
            let ordered = (byPatch[patch] ?? []).sorted { $0.sequence < $1.sequence }
            for (before, after) in zip(ordered, ordered.dropFirst()) where after.sequence > before.sequence + 1 {
                let a = eventEnd(before), b = eventStart(after)
                result.append(DateInterval(start: min(a, b), end: max(a, b)))
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    // MARK: - Libellés

    /// Raison de fin d'un segment de basale (ordre des `BasalEndReason` d'AndroidAPS : 0 réussite, 1 à 20 arrêts).
    public static func reasonLabel(_ code: Int) -> String {
        switch code {
        case 0: return "Fin normale"
        case 1: return "Suspension : glycémie basse"
        case 2: return "Suspension : glycémie basse prévue"
        case 3: return "Suspension automatique"
        case 4: return "Maximum horaire atteint"
        case 5: return "Maximum journalier atteint"
        case 6: return "Suspension manuelle"
        case 7: return "Occlusion"
        case 8: return "Patch expiré"
        case 9: return "Réservoir vide"
        case 20: return "Patch retiré"
        case 10...19: return "Arrêt par la pompe (code \(code))"
        default: return "Autre fin (code \(code))"
        }
    }

    static func bolusTypeLabel(_ type: Int) -> String {
        switch type {
        case 1: return "Normal"
        case 2: return "Étendu"
        case 3: return "Combiné"
        default: return "Inconnu"
        }
    }

    // MARK: - Outils

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func adjusted(_ date: Date, _ record: PumpRecord) -> Date {
        date.addingTimeInterval(-(record.clockOffset ?? 0))
    }

    /// Début de l'événement d'un enregistrement, à défaut l'heure de lecture.
    private static func eventStart(_ record: PumpRecord) -> Date {
        if let bolus = record.bolus { return adjusted(bolus.start, record) }
        if let basal = record.basal { return adjusted(basal.start, record) }
        if let total = record.dailyTotal { return total.date }
        return record.readAt
    }

    /// Fin de l'événement d'un enregistrement (un bolus est ponctuel).
    private static func eventEnd(_ record: PumpRecord) -> Date {
        if let basal = record.basal { return adjusted(basal.end, record) }
        return eventStart(record)
    }
}
