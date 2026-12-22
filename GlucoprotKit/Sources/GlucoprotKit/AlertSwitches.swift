import Foundation

// Interrupteur et seuils des alertes de Gluciprote (V103, points 22 et 33 : tout se règle dans la page Alertes). Rien ici
// n'agit sur une dose : `GlucoseUnit.hypoThreshold`, lu par le calculateur de bolus, reste à part.

/// Alertes que l'on peut désactiver une par une. La panne de pompe ou de cathéter n'y est pas : elle reste toujours active.
enum AlertSwitch: String, CaseIterable, Identifiable, Sendable {
    case hypoNow, hypo, fastFall, hyper, aboveExpected, fastRise, islandLow, islandHigh

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hypoNow: "Hypoglycémie"
        case .hypo: "Risque d'hypo"
        case .fastFall: "Baisse anormalement rapide"
        case .hyper: "Hyperglycémie ou risque d'hyper"
        case .aboveExpected: "Trop haut après le repas"
        case .fastRise: "Hausse anormalement rapide"
        case .islandLow: "Préalerte de glycémie basse"
        case .islandHigh: "Glycémie haute de l'îlot"
        }
    }

    static func of(_ kind: ForecastAlert.Kind) -> AlertSwitch? { AlertSwitch(rawValue: kind.rawValue) }
    static func of(_ event: GlucoseEvent) -> AlertSwitch { event == .high ? .islandHigh : .islandLow }
}

enum AlertSwitchStore {
    static func key(_ alert: AlertSwitch) -> String { "glucoprot.alertOn.\(alert.rawValue)" }

    /// Absent ou illisible : active.
    static func isOn(_ alert: AlertSwitch, defaults: UserDefaults? = AlertSoundStore.shared) -> Bool {
        defaults?.object(forKey: key(alert)) as? Bool ?? true
    }

    static func set(_ on: Bool, for alert: AlertSwitch, defaults: UserDefaults? = AlertSoundStore.shared) {
        defaults?.set(on, forKey: key(alert))
    }

    /// Une glycémie mesurée sous 55 mg/dL passe toujours, même alerte désactivée.
    static func allows(_ kind: ForecastAlert.Kind, latestMgdl: Double?, defaults: UserDefaults? = AlertSoundStore.shared) -> Bool {
        guard let alert = AlertSwitch.of(kind), !isOn(alert, defaults: defaults) else { return true }
        return kind == .hypoNow && (latestMgdl ?? .infinity) < AlertMonitor.nightFloor
    }

    /// Îlot : sous le seuil d'hypo, la glycémie basse passe toujours.
    static func allows(_ event: GlucoseEvent, mgdl: Double, defaults: UserDefaults? = AlertSoundStore.shared) -> Bool {
        isOn(.of(event), defaults: defaults) || (event == .low && mgdl < GlucoseUnit.mgdl.hypoThreshold)
    }
}

/// Seuils des alertes d'hypo et d'hyper de Gluciprote, en mg/dL.
enum AlertThresholds {
    static let hypoKey = "glucoprot.alert.hypo.mgdl"
    static let hyperKey = "glucoprot.alert.hyper.mgdl"
    static let hypoRange = 60.0...85.0
    static let hyperRange = 180.0...350.0

    static func hypo(_ defaults: UserDefaults? = AlertSoundStore.shared) -> Double {
        value(hypoKey, hypoRange, standard: GlucoseUnit.mgdl.hypoThreshold, defaults)
    }

    static func hyper(_ defaults: UserDefaults? = AlertSoundStore.shared) -> Double {
        value(hyperKey, hyperRange, standard: GlucoseForecast.hyperMgdl, defaults)
    }

    static func setHypo(_ value: Double, defaults: UserDefaults? = AlertSoundStore.shared) { set(value, hypoKey, hypoRange, defaults) }
    static func setHyper(_ value: Double, defaults: UserDefaults? = AlertSoundStore.shared) { set(value, hyperKey, hyperRange, defaults) }

    private static func value(_ key: String, _ range: ClosedRange<Double>, standard: Double, _ defaults: UserDefaults?) -> Double {
        guard let value = defaults?.object(forKey: key) as? Double, range.contains(value) else { return standard }
        return value
    }

    private static func set(_ value: Double, _ key: String, _ range: ClosedRange<Double>, _ defaults: UserDefaults?) {
        guard range.contains(value) else { return }
        defaults?.set(value, forKey: key)
    }
}
