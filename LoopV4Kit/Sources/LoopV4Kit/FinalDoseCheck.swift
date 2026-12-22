import Foundation

// Contrôle final d'une dose, le même pour tous les chemins (écran Bolus, montre, repas, corrections, plan duo ou carré),
// juste avant l'appel à la pompe (V103, D9). Logique pure. Il s'ajoute aux contrôles de chaque chemin, sans les remplacer.

public enum FinalDoseCheck {
    /// nil : la dose peut partir. Sinon, la phrase du refus.
    /// Un bolus manuel peut dépasser 25 U (seconde confirmation à l'écran, `BolusCeiling`), jamais le bolus maximum de Loop.
    public static func refusal(units: Double, maxBolus: Double?, automatic: Bool) -> String? {
        guard units.isFinite, units > 0 else { return "dose invalide." }
        guard let maxBolus, maxBolus.isFinite, maxBolus > 0 else { return "bolus maximum de Loop illisible." }
        guard units <= maxBolus + tolerance else { return "dose au-dessus du bolus maximum de Loop." }
        if automatic, units > BolusCeiling.limit + tolerance { return "dose au-dessus de 25 U en un envoi." }
        return nil
    }

    private static let tolerance = 1e-6
}

/// Numéro d'annulation (V103, tâche 20) : « Annuler tous les bolus » l'augmente. Un envoi retient le numéro au moment où il est
/// décidé ; s'il a changé juste avant l'appel à la pompe, l'envoi est abandonné et rien n'est parti.
public final class BolusCancellation: @unchecked Sendable {
    public static let shared = BolusCancellation()
    private let lock = NSLock()
    private var value = 0

    public init() {}
    public var generation: Int { lock.withLock { value } }
    public func cancelAll() { lock.withLock { value += 1 } }
    public func isCancelled(since generation: Int) -> Bool { self.generation != generation }
}
