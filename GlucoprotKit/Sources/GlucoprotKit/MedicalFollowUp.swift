import Foundation

/// Bilans médicaux réunis pour l'écran et pour le rapport de l'équipe soignante (V106, lot HI). Texte pur : le
/// rapport ne part que si la personne le partage. Aucune valeur n'est convertie, interprétée ou estimée.
enum MedicalFollowUp {
    /// Durée des mesures du capteur placées à côté de chaque bilan.
    static let contextDays = 90
    /// Lignes reprises par bilan dans le rapport.
    static let rowsPerBlock = 12

    struct Row: Equatable {
        let date: Date
        let value: String
        let source: String
        var unit: String? = nil
    }

    struct Block: Equatable {
        let title: String
        /// Du plus récent au plus ancien. Vide : aucune valeur enregistrée.
        let rows: [Row]
        /// Vrai : les lignes n'ont pas toutes la même unité. Aucune conversion n'est faite.
        var mixedUnits: Bool { Set(rows.compactMap(\.unit)).count > 1 }
    }

    struct Inputs {
        /// Saisies de la personne, retirées comprises : seules les saisies non retirées sont reprises.
        var entries: [MedicalEntry] = []
        var lipids: [LipidResult] = []
        var weights: [WeightEntry] = []
        /// Jours de Santé (tension), lus dans le cache de l'iPhone.
        var vitals: [DailyVitals] = []
        /// Mesures du capteur, telles qu'enregistrées.
        var readings: [GlucoseReading] = []
        /// Périodes de capteur jugé suspect, écartées comme dans le suivi.
        var suspect: [DateInterval] = []
    }

    struct ChronologyRow: Equatable {
        let date: Date
        let title: String
        /// Mesures du capteur des 90 jours entiers qui précèdent le bilan.
        let stats: FollowUpStats
    }

    static func blocks(_ inputs: Inputs) -> [Block] {
        let entries = MedicalRecords.active(inputs.entries)
        func manual(_ kind: MedicalKind) -> [Row] {
            entries.filter { $0.kind == kind }.map { Row(date: $0.date, value: $0.display, source: $0.sourceText, unit: $0.unit) }
        }
        func block(_ title: String, _ rows: [Row]) -> Block { Block(title: title, rows: rows.sorted { $0.date > $1.date }) }
        let triglycerides = inputs.lipids.compactMap { result in
            result.triglycerides.map {
                Row(date: result.date, value: "\(MedicalEntry.number($0)) g/L", source: "Bilan lipidique saisi dans Gluciprote",
                    unit: "g/L")
            }
        }
        let weights = inputs.weights.map {
            Row(date: $0.date, value: "\(MedicalEntry.number($0.kg)) kg", source: "Pesées enregistrées dans Gluciprote", unit: "kg")
        }
        let measured = inputs.vitals.compactMap { day -> Row? in
            guard let systolic = day.systolic, let diastolic = day.diastolic else { return nil }
            return Row(date: day.day, value: "\(Int(systolic.rounded()))/\(Int(diastolic.rounded())) mmHg",
                       source: "Santé, moyenne du jour", unit: "mmHg")
        }
        var result = [MedicalKind.hba1c, .creatinine, .egfr, .albuminCreatinine, .urea].map { block($0.label, manual($0)) }
        result.append(block("Triglycérides", triglycerides))
        result.append(block("Poids", weights))
        result.append(block("Tension", manual(.bloodPressure) + measured))
        result.append(block(MedicalKind.qualityOfLife.label, manual(.qualityOfLife)))
        // L'IRM n'apparaît que si un compte rendu a été fourni.
        let mri = manual(.mriReport)
        if !mri.isEmpty { result.append(block(MedicalKind.mriReport.label, mri)) }
        return result
    }

    /// Chronologie des bilans de laboratoire, le plus récent d'abord, chacun à côté des mesures du capteur des
    /// 90 jours qui le précèdent. Les textes (notes, compte rendu d'IRM), le poids et la tension n'y figurent pas.
    static func chronology(_ inputs: Inputs, calendar: Calendar, limit: Int? = nil) -> [ChronologyRow] {
        var items = MedicalRecords.active(inputs.entries).filter { !$0.kind.isText && $0.kind != .bloodPressure }
            .map { (date: $0.date, title: "\($0.kind.label) : \($0.display)") }
        items += inputs.lipids.compactMap { result in
            result.triglycerides.map { (date: result.date, title: "Triglycérides : \(MedicalEntry.number($0)) g/L") }
        }
        items.sort { ($0.date, $0.title) > ($1.date, $1.title) }
        return items.prefix(limit ?? items.count).map {
            ChronologyRow(date: $0.date, title: $0.title,
                          stats: FollowUpStats.make(days: contextDays, now: $0.date, calendar: calendar,
                                                    readings: inputs.readings, suspect: inputs.suspect))
        }
    }

    /// Les mesures du capteur à côté d'un bilan : période, couverture et unité toujours dites.
    static func context(_ stats: FollowUpStats, unit: GlucoseUnit, calendar: Calendar) -> String {
        let period = "Capteur, du \(day(stats.interval.start, calendar)) au \(day(stats.interval.end.addingTimeInterval(-1), calendar))"
        guard stats.status != .noData, let inRange = stats.inRange, let mean = stats.meanMgdl else {
            return "\(period) : aucune mesure enregistrée."
        }
        func value(_ mgdl: Double) -> String { MedicalExport.fr(mgdl * unit.fromMgdl, unit.fractionDigits) }
        let partial = stats.status == .partial ? "période partielle, " : ""
        return "\(period) : \(partial)couverture \(stats.coveragePercent) %, "
            + "dans la cible \(FollowUpTable.target(unit)) : \(MedicalExport.fr(inRange, 0)) %, "
            + "moyenne : \(value(mean)) \(unit.label)."
    }

    static func report(_ inputs: Inputs, unit: GlucoseUnit, now: Date, calendar: Calendar) -> String {
        var lines = ["Bilans médicaux réunis avec Gluciprote le \(day(now, calendar))",
                     "Les valeurs sont celles saisies ou enregistrées sur l’iPhone, dans l’unité donnée par leur source. Aucune conversion n’est faite. Une valeur absente est indiquée comme telle.",
                     ""]
        for block in blocks(inputs) {
            lines.append(block.title)
            if block.rows.isEmpty { lines.append("  Aucune valeur enregistrée.") }
            if block.mixedUnits { lines.append("  Unités différentes selon les lignes : aucune conversion n’est faite.") }
            lines += block.rows.prefix(rowsPerBlock).map { "  \(day($0.date, calendar)) : \($0.value) (\($0.source))" }
            if block.rows.count > rowsPerBlock {
                let older = block.rows.count - rowsPerBlock
                lines.append(older == 1 ? "  1 valeur plus ancienne n’est pas reprise."
                                        : "  \(older) valeurs plus anciennes ne sont pas reprises.")
            }
            lines.append("")
        }
        lines += ["Chronologie et périodes glycémiques",
                  "Chaque bilan est placé à côté des mesures du capteur des \(contextDays) jours entiers qui le précèdent. Aucun lien de cause à effet n’en est déduit."]
        let rows = chronology(inputs, calendar: calendar)
        if rows.isEmpty { lines.append("  Aucun bilan enregistré.") }
        for row in rows {
            lines.append("  \(day(row.date, calendar)) : \(row.title)")
            lines.append("    \(context(row.stats, unit: unit, calendar: calendar))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func day(_ date: Date, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "dd/MM/yyyy"
        return formatter.string(from: date)
    }
}
