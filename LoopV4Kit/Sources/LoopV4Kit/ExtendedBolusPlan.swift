// Bolus carré et mixte (point 5, lot 12) : répartition pure de l'insuline d'un bolus réparti dans le temps.
// NON BRANCHÉ : aucune vue, aucun envoi vers la pompe. Voir .team/conception-l12.md.
import Foundation

public struct ExtendedBolusPlan: Equatable {
    /// Résolution de la pompe Medtrum (0,05 U, voir SetBolusPacket : montant / 0,05).
    public static let step = 0.05
    /// Durée minimale et maximale proposées (à valider par l'utilisateur, voir la conception).
    public static let minMinutes = 30.0
    public static let maxMinutes = 8 * 60.0

    public let start: Date
    /// Part délivrée tout de suite (0 pour un carré pur).
    public let immediateUnits: Double
    /// Part répartie sur `minutes`.
    public let extendedUnits: Double
    public let minutes: Double

    public var totalUnits: Double { immediateUnits + extendedUnits }
    public var end: Date { start.addingTimeInterval(minutes * 60) }

    /// `immediateShare` entre 0 (carré) et 1 (normal, refusé ici car sans répartition). nil si une entrée est invalide.
    /// Arrondi à 0,05 U : la part immédiate est arrondie, le reste réparti reçoit la différence (le total est conservé).
    public init?(start: Date, totalUnits: Double, immediateShare: Double, minutes: Double) {
        guard totalUnits.isFinite, totalUnits > 0, immediateShare.isFinite, (0...1).contains(immediateShare),
              minutes.isFinite, (Self.minMinutes...Self.maxMinutes).contains(minutes) else { return nil }
        let total = Self.round(totalUnits)
        let immediate = Self.round(total * immediateShare)
        let extended = Self.round(total - immediate)
        guard extended >= Self.step else { return nil }
        self.start = start
        self.immediateUnits = immediate
        self.extendedUnits = extended
        self.minutes = minutes
    }

    /// Insuline réellement délivrée à `now` (part immédiate dès le départ, répartition linéaire ensuite).
    public func deliveredUnits(at now: Date) -> Double {
        guard now >= start else { return 0 }
        let elapsed = min(1, now.timeIntervalSince(start) / (minutes * 60))
        return Self.round(immediateUnits + extendedUnits * elapsed)
    }

    /// Partie programmée et pas encore délivrée : à compter dans le plafond, les verrous et l'exclusion de rattrapage.
    public func undeliveredUnits(at now: Date) -> Double {
        max(0, Self.round(totalUnits - deliveredUnits(at: now)))
    }

    /// Doses de l'insuline active : la part immédiate au départ, puis des tranches égales de `delta` secondes
    /// (comme LoopKit découpe une dose continue). La somme des tranches égale exactement le total.
    public func slices(delta: TimeInterval = 5 * 60) -> [(date: Date, units: Double)] {
        var out: [(Date, Double)] = []
        if immediateUnits > 0 { out.append((start, immediateUnits)) }
        let count = max(1, Int((minutes * 60 / delta).rounded(.up)))
        var placed = 0.0
        for index in 0..<count {
            let units = index == count - 1 ? Self.round(extendedUnits - placed) : Self.round(extendedUnits / Double(count))
            placed = Self.round(placed + units)
            out.append((start.addingTimeInterval(Double(index) * delta), units))
        }
        return out
    }

    /// Interrompue à `now` : ce qui a été délivré reste, le reste n'est plus compté.
    public func delivered(whenCancelledAt now: Date) -> Double { deliveredUnits(at: now) }

    private static func round(_ value: Double) -> Double { (value / step).rounded() * step }
}
