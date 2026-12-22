import Foundation

/// Capteur suspect (V103, B5 et B6) : périodes marquées par l'utilisateur, exclues des statistiques et des rapports.
/// Les mesures ne sont jamais effacées ; Loop, les alertes et les doses ne lisent pas ces périodes.
enum SensorDoubt {
    /// Écart maximal entre la mesure au doigt et la mesure du capteur comparée.
    static let maxDelay: TimeInterval = 10 * 60

    /// Mesures retenues : celles du capteur d'une période suspecte sont retirées, les mesures au doigt restent.
    static func trusted(_ readings: [GlucoseReading], excluding intervals: [DateInterval]) -> [GlucoseReading] {
        guard !intervals.isEmpty else { return readings }
        return readings.filter { reading in
            !reading.source.isSensor || !intervals.contains { $0.contains(reading.date) }
        }
    }

    /// Temps suspect à l'intérieur de `interval`, les périodes qui se chevauchent comptées une fois.
    static func excludedDuration(in interval: DateInterval, intervals: [DateInterval]) -> TimeInterval {
        var total: TimeInterval = 0
        var covered = interval.start
        for suspect in intervals.sorted(by: { $0.start < $1.start }) {
            let start = max(suspect.start, covered)
            let end = min(suspect.end, interval.end)
            guard end > start else { continue }
            total += end.timeIntervalSince(start)
            covered = end
        }
        return total
    }

    /// Mesure au doigt face à la mesure du capteur la plus proche. nil : aucune mesure assez proche.
    struct Comparison: Identifiable, Equatable {
        let finger: GlucoseReading
        let sensor: GlucoseReading?
        var id: UUID { finger.id }

        /// Capteur moins doigt, en mg/dL.
        var difference: Double? { sensor.map { $0.mgdl - finger.mgdl } }
        /// Écart rapporté à la mesure au doigt, en %.
        var percent: Double? {
            guard let difference, finger.mgdl > 0 else { return nil }
            return difference / finger.mgdl * 100
        }
        /// Heure du capteur moins heure du doigt, en secondes.
        var delay: TimeInterval? { sensor.map { $0.date.timeIntervalSince(finger.date) } }
    }

    /// Une comparaison par mesure au doigt, la plus récente d'abord. Les mesures suspectes restent comparées.
    static func comparisons(_ readings: [GlucoseReading]) -> [Comparison] {
        let sensor = readings.filter { $0.source.isSensor }
        return readings.filter { $0.source == .manual }.sorted { $0.date > $1.date }.map { finger in
            let nearest = sensor.min {
                abs($0.date.timeIntervalSince(finger.date)) < abs($1.date.timeIntervalSince(finger.date))
            }
            return Comparison(finger: finger,
                              sensor: nearest.flatMap { abs($0.date.timeIntervalSince(finger.date)) <= maxDelay ? $0 : nil })
        }
    }
}

extension Settings {
    func trustedReadings(_ readings: [GlucoseReading]) -> [GlucoseReading] {
        SensorDoubt.trusted(readings, excluding: suspectIntervals)
    }

    /// Phrase qui dit l'exclusion à l'écran ; nil si aucune période suspecte ne touche `interval`.
    func suspectNotice(in interval: DateInterval) -> String? {
        let excluded = SensorDoubt.excludedDuration(in: interval, intervals: suspectIntervals)
        guard excluded > 0 else { return nil }
        return "Capteur jugé suspect : les mesures de \(MedicalExport.duration(minutes: excluded / 60)) sont exclues de ces chiffres."
    }
}
