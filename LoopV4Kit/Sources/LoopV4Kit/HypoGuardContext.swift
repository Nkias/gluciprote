import Foundation

// Dernier repas avec bolus et plus bas prévu, donnés à la garde anti-hypo pour sa pause d'après repas (V103, décision
// de l'utilisateur). Une donnée absente ou trop ancienne ne rend jamais une alarme muette.

extension HypoGuard.MealContext {
    /// Un repas compte s'il a un vrai bolus autour de lui (de 45 min avant à 60 min après) : une correction isolée ou une
    /// saisie sans insuline ne déclenche aucune pause.
    public init(input: GhostInput) {
        let boluses = (input.injectedBoluses ?? []).filter { $0.units > 0 }
        let meal = input.meals
            .filter { $0.carbs >= 5 && $0.date <= input.date }
            .filter { meal in boluses.contains { (-45 * 60...60 * 60).contains($0.date.timeIntervalSince(meal.date)) } }
            .map(\.date).max()
        let ahead = input.predicted.filter { $0.date >= input.date && $0.mgdl.isFinite }
        self.init(lastBolusedMeal: meal, predictedMinimum: ahead.map(\.mgdl).min())
    }
}

/// Dernier contexte calculé par la boucle, lu par la garde. En mémoire seulement : au lancement, il est inconnu.
public final class HypoGuardContext: @unchecked Sendable {
    public static let shared = HypoGuardContext()
    /// Au-delà, la prévision a pu changer : contexte inconnu, l'alarme sonne.
    public static let freshness: TimeInterval = 11 * 60

    private let lock = NSLock()
    private var stored: (date: Date, meal: HypoGuard.MealContext)?
    public init() {}

    public func update(_ input: GhostInput) {
        let meal = HypoGuard.MealContext(input: input)
        lock.withLock { stored = (input.date, meal) }
    }

    public func current(now: Date) -> HypoGuard.MealContext {
        lock.withLock {
            guard let stored, abs(now.timeIntervalSince(stored.date)) <= Self.freshness else {
                return HypoGuard.MealContext(lastBolusedMeal: nil, predictedMinimum: nil)
            }
            return stored.meal
        }
    }
}
