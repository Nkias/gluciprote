import Foundation

// Son des alertes qui peuvent rester silencieuses (V102, demande de conception). « Muet » ne coupe que le son :
// l'alerte se déclenche, s'affiche et s'inscrit comme avant, aucun seuil ni aucune garde de Loop ne change.
// Les alertes critiques (hypo, risque d'hypo, panne de pompe, garde anti-hypo) n'ont pas de choix ici.

/// Quand une alerte sonne.
enum AlertSoundChoice: String, CaseIterable, Identifiable, Sendable {
    case always, notAtNight, silent

    var id: String { rawValue }

    var label: String {
        switch self {
        case .always: "Toujours"
        case .notAtNight: "Pas la nuit"
        case .silent: "Muet"
        }
    }

    /// Nuit : de 0 h à 6 h, comme le reste de l'app.
    static func isNight(_ now: Date, calendar: Calendar = .current) -> Bool {
        (0..<6).contains(calendar.component(.hour, from: now))
    }

    func isSilent(at now: Date, calendar: Calendar = .current) -> Bool {
        switch self {
        case .always: false
        case .notAtNight: Self.isNight(now, calendar: calendar)
        case .silent: true
        }
    }
}

/// Alertes dont le son se règle.
enum AlertSoundGroup: String, CaseIterable, Identifiable, Sendable {
    /// Préalerte basse de l'îlot, au-dessus du seuil d'hypo.
    case lowPrealert
    /// Hyper prévue, et glycémie haute de l'îlot.
    case hyper
    case afterMeal
    case fastRise
    /// Baisse anormalement rapide : sonne toujours sous 55, quel que soit le choix.
    case fastFall

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lowPrealert: "Préalerte de glycémie basse"
        case .hyper: "Glycémie haute ou hyper prévue"
        case .afterMeal: "Trop haut après le repas"
        case .fastRise: "Hausse anormalement rapide"
        case .fastFall: "Baisse anormalement rapide"
        }
    }

    /// Nil : alerte critique, son non réglable ici.
    static func group(for kind: ForecastAlert.Kind) -> AlertSoundGroup? {
        switch kind {
        case .hyper: .hyper
        case .aboveExpected: .afterMeal
        case .fastRise: .fastRise
        case .fastFall: .fastFall
        default: nil
        }
    }

    static func group(for event: GlucoseEvent) -> AlertSoundGroup {
        event == .high ? .hyper : .lowPrealert
    }
}

/// Choix rangés dans l'App Group : Loop et Gluciprote seule appliquent les mêmes.
enum AlertSoundStore {
    static func key(_ group: AlertSoundGroup) -> String { "glucoprot.alertSound.\(group.rawValue)" }

    static var shared: UserDefaults? { UserDefaults(suiteName: AppGroup.identifier) }

    /// Sans choix : « Toujours », ou « Muet » pour les hausses si l'ancien interrupteur « Son des alarmes d'hyper » était
    /// coupé. Valeur illisible : jamais moins de son que ce réglage.
    static func choice(_ group: AlertSoundGroup, hyperAlarms: Bool, defaults: UserDefaults? = shared) -> AlertSoundChoice {
        if let raw = defaults?.string(forKey: key(group)), let choice = AlertSoundChoice(rawValue: raw) { return choice }
        return group != .lowPrealert && group != .fastFall && !hyperAlarms ? .silent : .always
    }

    static func set(_ choice: AlertSoundChoice, for group: AlertSoundGroup, defaults: UserDefaults? = shared) {
        defaults?.set(choice.rawValue, forKey: key(group))
    }

    /// L'îlot doit-il rester silencieux ? Sous le seuil d'hypo, il sonne toujours, quel que soit le choix de la préalerte.
    static func islandIsSilent(_ event: GlucoseEvent, mgdl: Double, hyperAlarms: Bool, now: Date,
                               calendar: Calendar = .current, defaults: UserDefaults? = shared) -> Bool {
        if event == .low, mgdl < GlucoseUnit.mgdl.hypoThreshold { return false }
        return choice(.group(for: event), hyperAlarms: hyperAlarms, defaults: defaults).isSilent(at: now, calendar: calendar)
    }
}

/// Seuil de la préalerte basse (notification et couleur de l'îlot). N'agit ni sur Loop ni sur l'alerte d'hypo à 70.
enum LowPrealertThreshold {
    static let key = "glucoprot.lowPrealert.mgdl"
    static let choices: [Double] = [75, 80, 85, 90]
    static let standard = 80.0
    /// Retour au calme : 10 mg/dL au-dessus du seuil.
    static let hysteresis = 10.0

    static func current(_ defaults: UserDefaults? = AlertSoundStore.shared) -> Double {
        guard let value = defaults?.object(forKey: key) as? Double, choices.contains(value) else { return standard }
        return value
    }

    static func set(_ value: Double, defaults: UserDefaults? = AlertSoundStore.shared) {
        guard choices.contains(value) else { return }
        defaults?.set(value, forKey: key)
    }
}
