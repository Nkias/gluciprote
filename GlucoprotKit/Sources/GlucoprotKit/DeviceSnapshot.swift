import Foundation

/// État des appareils lu dans Loop (lecture seule). Tout champ est optionnel : une donnée absente reste `nil`
/// et ne déclenche jamais d'alerte.
public struct LoopDeviceSnapshot: Equatable, Sendable {
    /// Basale en cours (U/h) : débit de la basale temporaire de Loop, ou basale programmée, 0 si suspendue.
    public var activeBasalRate: Double?
    /// Basale programmée à cet instant (U/h).
    public var scheduledBasalRate: Double?
    /// Vrai si Loop a remplacé la basale programmée par une basale temporaire.
    public var basalModifiedByLoop: Bool?
    public var lastLoopCompleted: Date?
    public var reservoirUnits: Double?
    /// Fin du patch (date). Loop n'expose que le pourcentage d'usure : cette date reste `nil` côté Loop.
    public var pumpExpiry: Date?
    public var sensorExpiry: Date?
    /// Usure du patch et du capteur selon Loop, de 0 à 1.
    public var pumpLifecyclePercent: Double?
    public var sensorLifecyclePercent: Double?

    public init(activeBasalRate: Double? = nil, scheduledBasalRate: Double? = nil, basalModifiedByLoop: Bool? = nil,
                lastLoopCompleted: Date? = nil, reservoirUnits: Double? = nil, pumpExpiry: Date? = nil,
                sensorExpiry: Date? = nil, pumpLifecyclePercent: Double? = nil, sensorLifecyclePercent: Double? = nil) {
        self.activeBasalRate = activeBasalRate
        self.scheduledBasalRate = scheduledBasalRate
        self.basalModifiedByLoop = basalModifiedByLoop
        self.lastLoopCompleted = lastLoopCompleted
        self.reservoirUnits = reservoirUnits
        self.pumpExpiry = pumpExpiry
        self.sensorExpiry = sensorExpiry
        self.pumpLifecyclePercent = pumpLifecyclePercent
        self.sensorLifecyclePercent = sensorLifecyclePercent
    }
}

/// Un point à signaler dans la carte « À vérifier ».
public enum DeviceIssue: String, Equatable, Sendable, CaseIterable {
    case loopStale, reservoirLow, pumpExpiring, sensorExpiring

    /// Texte de la carte, en français.
    public var text: String {
        switch self {
        case .loopStale: return "La boucle n'a pas tourné depuis un moment."
        case .reservoirLow: return "Le réservoir est bientôt vide."
        case .pumpExpiring: return "Le patch arrive en fin de vie."
        case .sensorExpiring: return "Le capteur arrive en fin de vie."
        }
    }
}

/// Règle pure : ce qu'il faut signaler d'après l'état des appareils.
public enum DeviceCheck {
    /// Boucle trop ancienne au-delà de ce délai.
    public static let loopStaleAfter: TimeInterval = 20 * 60
    /// Réservoir bas sous ce seuil (U).
    public static let reservoirLowUnits: Double = 20
    /// Patch ou capteur proche de la fin : délai restant en deçà duquel on signale.
    public static let expiryWarning: TimeInterval = 8 * 60 * 60
    /// Usure (0 à 1) à partir de laquelle on signale quand seule la progression est connue.
    public static let lifecycleWarningPercent: Double = 0.9

    public static func issues(snapshot: LoopDeviceSnapshot, now: Date) -> [DeviceIssue] {
        var result: [DeviceIssue] = []
        if let last = snapshot.lastLoopCompleted, now.timeIntervalSince(last) > loopStaleAfter {
            result.append(.loopStale)
        }
        if let units = snapshot.reservoirUnits, units < reservoirLowUnits {
            result.append(.reservoirLow)
        }
        if isEnding(expiry: snapshot.pumpExpiry, percent: snapshot.pumpLifecyclePercent, now: now) {
            result.append(.pumpExpiring)
        }
        if isEnding(expiry: snapshot.sensorExpiry, percent: snapshot.sensorLifecyclePercent, now: now) {
            result.append(.sensorExpiring)
        }
        return result
    }

    private static func isEnding(expiry: Date?, percent: Double?, now: Date) -> Bool {
        if let expiry, expiry.timeIntervalSince(now) < expiryWarning { return true }
        if let percent, percent >= lifecycleWarningPercent { return true }
        return false
    }
}
