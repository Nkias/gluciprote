import Foundation

// Doses réelles de l'onglet Fantôme (lot 11, point 4) : recomptées d'après le journal d'insuline à jour, où une
// dose effacée dans Loop (`removedFromLoop`) ou envoyée au simulateur n'est plus comptée. Le champ
// `realBolusUnits` des décisions est noté à chaque boucle, avant ces retraits : un déjeuner y valait
// 29,4 U (14,7 U déclarés puis 14,7 U de la pompe) au lieu de 14,7 U. Fonctions pures, lecture seule.

public enum GhostRealDoses {
    /// Bolus réellement injectés du journal : doublons retirés de Loop et doses du simulateur exclus.
    public static func doses(from entries: [InsulinLogEntry]) -> [PlannedDose] {
        entries.filter { $0.kind == .bolus && $0.injected }
            .compactMap { entry -> PlannedDose? in
                guard let units = entry.units, units.isFinite, units > 0 else { return nil }
                return PlannedDose(date: entry.date, units: units)
            }
            .sorted { $0.date < $1.date }
    }

    /// Doses réelles de la période `[from, to]` : celles du journal d'insuline, ou à défaut `fallback` (valeurs
    /// des décisions) si le journal est illisible (nil) ou n'a aucune ligne de bolus dans la période. Une dose
    /// effacée de Loop reste une ligne du journal : son absence totale signale un journal incomplet, pas un jour
    /// sans insuline.
    public static func resolve(entries: [InsulinLogEntry]?, fallback: [PlannedDose], from: Date,
                               to: Date) -> [PlannedDose] {
        guard let entries else { return fallback }
        let inRange = entries.filter { $0.kind == .bolus && $0.date >= from && $0.date <= to }
        guard !inRange.isEmpty else { return fallback }
        return doses(from: inRange)
    }

    /// Doses réelles notées dans les décisions (une par boucle qui en a vu), avant tout retrait.
    static func fromDecisions(_ decisions: [GhostDecision]) -> [PlannedDose] {
        decisions.filter { $0.realBolusUnits > 0 && $0.realBolusUnits.isFinite }
            .map { PlannedDose(date: $0.date, units: $0.realBolusUnits) }
    }
}
