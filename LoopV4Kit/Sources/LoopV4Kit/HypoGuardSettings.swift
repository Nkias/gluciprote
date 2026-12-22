import Foundation

// Réglages de la garde anti-hypo et du verrou de prévision basse (V103, décisions de conception : chaque seuil
// modifiable et chaque déclencheur désactivable par lui, valeurs d'origine par défaut, alarme sous 55 toujours active).
// ATTENTION : ces valeurs décident aussi des coupures de basale (garde) et des doses automatiques (verrou V2).

/// Quand une alarme de la garde sonne. Muette, elle s'affiche, coupe la basale et reste dans le journal.
public enum GuardSoundChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case always, notAtNight, silent
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .always: return "Toujours"
        case .notAtNight: return "Pas la nuit"
        case .silent: return "Muet"
        }
    }

    /// Nuit : de 0 h à 6 h, comme le reste de l'app.
    public func isSilent(at date: Date, timeZone: TimeZone = .current) -> Bool {
        switch self {
        case .always: return false
        case .notAtNight: return NightWindow.contains(date, timeZone: timeZone)
        case .silent: return true
        }
    }
}

public struct HypoGuardSettings: Codable, Equatable, Sendable {
    /// Sous cette glycémie, la garde alerte et sonne toujours, quels que soient les réglages.
    public static let floor = 55.0

    public var urgentEnabled = true
    /// Glycémie basse, en mg/dL.
    public var urgentLow = 70.0
    public var fastEnabled = true
    public var fastCeiling = 100.0
    /// Vitesse de chute, en mg/dL par minute (nombre positif).
    public var fastRate = 2.0
    public var slowEnabled = true
    public var slowCeiling = 95.0
    /// Perte minimale en 15 min, en mg/dL.
    public var slowDrop = 5.0
    /// Coupure de basale après une hypo ou une chute brutale, et après une baisse progressive, en minutes.
    public var longCutMinutes = 60
    public var shortCutMinutes = 30
    public var fastSound = GuardSoundChoice.always
    public var slowSound = GuardSoundChoice.always
    /// Après un repas avec bolus, la baisse progressive ne sonne que si la prévision passe sous 70.
    public var quietAfterMeal = true
    public var quietAfterMealHours = 2.0

    public init() {}

    /// Vitesse de chute en clair (« 2 » ou « 2,5 »).
    public var fastRateText: String { LoopActions.number(fastRate, digits: 1) }

    // Bornes : au-delà, une valeur lue ou saisie est ramenée à la limite.
    public static let urgentLowRange = 60.0...80.0
    public static let fastCeilingRange = 80.0...130.0
    public static let fastRateRange = 1.0...4.0
    public static let slowCeilingRange = 75.0...110.0
    public static let slowDropRange = 3.0...20.0
    public static let longCutRange = 30...120
    public static let shortCutRange = 15...60
    public static let quietHoursRange = 1.0...4.0

    public func clamped() -> HypoGuardSettings {
        let standard = HypoGuardSettings()
        func fit(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
        }
        func fit(_ value: Int, _ range: ClosedRange<Int>) -> Int { min(max(value, range.lowerBound), range.upperBound) }
        var s = self
        s.urgentLow = fit(urgentLow, Self.urgentLowRange, standard.urgentLow)
        s.fastCeiling = fit(fastCeiling, Self.fastCeilingRange, standard.fastCeiling)
        s.fastRate = fit(fastRate, Self.fastRateRange, standard.fastRate)
        s.slowCeiling = fit(slowCeiling, Self.slowCeilingRange, standard.slowCeiling)
        s.slowDrop = fit(slowDrop, Self.slowDropRange, standard.slowDrop)
        s.longCutMinutes = fit(longCutMinutes, Self.longCutRange)
        s.shortCutMinutes = fit(shortCutMinutes, Self.shortCutRange)
        s.quietAfterMealHours = fit(quietAfterMealHours, Self.quietHoursRange, standard.quietAfterMealHours)
        return s
    }

    /// Un champ absent ou illisible reprend sa valeur d'origine : jamais une protection de moins.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ standard: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? standard
        }
        urgentEnabled = value(.urgentEnabled, true)
        urgentLow = value(.urgentLow, urgentLow)
        fastEnabled = value(.fastEnabled, true)
        fastCeiling = value(.fastCeiling, fastCeiling)
        fastRate = value(.fastRate, fastRate)
        slowEnabled = value(.slowEnabled, true)
        slowCeiling = value(.slowCeiling, slowCeiling)
        slowDrop = value(.slowDrop, slowDrop)
        longCutMinutes = value(.longCutMinutes, longCutMinutes)
        shortCutMinutes = value(.shortCutMinutes, shortCutMinutes)
        fastSound = value(.fastSound, .always)
        slowSound = value(.slowSound, .always)
        quietAfterMeal = value(.quietAfterMeal, true)
        quietAfterMealHours = value(.quietAfterMealHours, quietAfterMealHours)
        self = clamped()
    }
}

public final class HypoGuardSettingsStore: @unchecked Sendable {
    public static let key = "loopv4.hypoGuard.settings"
    public static let lowPredictionKey = "loopv4.lock.lowPrediction"
    public static let lowPredictionRange = 70.0...100.0
    public static let lowPredictionStandard = 90.0

    private let defaults: UserDefaults
    public init(defaults: UserDefaults? = UserDefaults(suiteName: GhostJournal.appGroup)) { self.defaults = defaults ?? .standard }

    public var settings: HypoGuardSettings {
        get {
            defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(HypoGuardSettings.self, from: $0) } ?? HypoGuardSettings()
        }
        set { if let data = try? JSONEncoder().encode(newValue.clamped()) { defaults.set(data, forKey: Self.key) } }
    }

    /// Verrou V2 : sous ce minimum prévu, aucune dose automatique.
    public var lowPredictionLimit: Double {
        get {
            guard let value = defaults.object(forKey: Self.lowPredictionKey) as? Double, value.isFinite else { return Self.lowPredictionStandard }
            return min(max(value, Self.lowPredictionRange.lowerBound), Self.lowPredictionRange.upperBound)
        }
        set {
            guard newValue.isFinite else { return }
            defaults.set(min(max(newValue, Self.lowPredictionRange.lowerBound), Self.lowPredictionRange.upperBound), forKey: Self.lowPredictionKey)
        }
    }
}

// MARK: - Trace des alarmes

/// Une alarme de la garde, gardée pour savoir après coup pourquoi elle a sonné.
public struct HypoGuardEvent: Codable, Equatable, Sendable {
    public var date: Date
    public var trigger: HypoGuard.Trigger
    public var glucose: Double
    public var ratePerMinute: Double?
    public var cut: String
    public var sounded: Bool

    public init(date: Date, decision: HypoGuard.Decision, cut: HypoGuard.CutOutcome, sounded: Bool) {
        self.date = date
        trigger = decision.trigger
        glucose = decision.glucose
        ratePerMinute = decision.ratePerMinute
        self.sounded = sounded
        switch cut {
        case .started: self.cut = "basale coupée"
        case .alreadyCut: self.cut = "basale déjà coupée"
        case .manual: self.cut = "coupure à faire sur le PDM"
        case .failed: self.cut = "coupure échouée"
        }
    }

    public func line(timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR"); f.timeZone = timeZone; f.dateFormat = "dd/MM HH:mm"
        let name: String
        switch trigger {
        case .urgentLow: name = "hypoglycémie"
        case .fastDrop: name = "chute brutale"
        case .slowDrop: name = "baisse progressive"
        }
        let rate = ratePerMinute.map { ", \(LoopActions.number($0, digits: 1)) mg/dL par minute" } ?? ""
        return "\(f.string(from: date)) : \(name), \(Int(glucose.rounded())) mg/dL\(rate), \(cut)\(sounded ? "" : ", sans son")"
    }
}

public final class HypoGuardJournal: @unchecked Sendable {
    public static let shared = HypoGuardJournal(directory: FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: GhostJournal.appGroup)?
        .appendingPathComponent("Library/Application Support/LoopV4/hypo-guard", isDirectory: true))

    private let journal: DailyJournal<HypoGuardEvent>?
    public init(directory: URL?, writer: JournalWriter = .shared) {
        journal = directory.map { DailyJournal(directory: $0, prefix: "alarms", retentionDays: nil, dateOf: { $0.date }, writer: writer) }
    }
    public func append(_ event: HypoGuardEvent) { journal?.append(event, now: event.date) }
    public func events(from start: Date, to end: Date) -> [HypoGuardEvent] { journal?.lines(from: start, to: end) ?? [] }
}
