import Foundation

/// Cycle de vie de l'activité en direct (v98, tâche JM). Décision pure : l'activité n'est JAMAIS coupée par Loop tant
/// qu'elle est active ; elle n'est recréée que si elle est absente, terminée, fermée ou périmée, ou si elle approche
/// la limite de 8 h d'iOS. Une activité ne peut être démarrée qu'avec l'app au premier plan (compte gratuit, pas de push).
public enum LiveActivityLifecycle {
    /// État de l'activité, recopié de `ActivityState` côté Loop.
    public enum Phase: Equatable, Sendable { case active, stale, ended, dismissed, absent }

    public enum Decision: Equatable, Sendable {
        /// Rien à faire : l'activité ne peut pas être recréée en arrière-plan.
        case keep
        /// Mise à jour en place, sans `end` ni `request`.
        case update
        /// Créer la nouvelle activité d'abord, terminer l'ancienne ensuite (jamais d'écran vide entre les deux).
        case recreate
    }

    /// iOS impose 8 h ; on renouvelle à 7 h, au premier plan seulement.
    /// Une activité plus jeune que cela n'est pas recréée pour cause de péremption.
    public static let minRecreationAge: TimeInterval = 10 * 60

    public static let renewalAge: TimeInterval = 7 * 3600

    /// (V104) Une glycémie est dite périmée 15 min après sa mesure.
    public static let glucoseStaleDelay: TimeInterval = 15 * 60

    /// (V104) Péremption d'une activité recréée. nil : activité terminée ou sans suivi, rien ne périme.
    public static func staleDate(measuredAt: Date, ended: Bool, glucoseFree: Bool) -> Date? {
        ended || glucoseFree ? nil : measuredAt.addingTimeInterval(glucoseStaleDelay)
    }

    /// (V104) Activité d'un lancement précédent à reprendre : une active, sinon une périmée (une mise à jour la ravive).
    public static func resumeIndex(_ phases: [Phase]) -> Int? {
        phases.firstIndex(of: .active) ?? phases.firstIndex(of: .stale)
    }

    public static func decide(phase: Phase, age: TimeInterval, foreground: Bool) -> Decision {
        switch phase {
        case .active:
            return foreground && age >= renewalAge ? .recreate : .update
        case .stale:
            // Périmée : une mise à jour la ravive en arrière-plan, la recréation attend le premier plan. Pas de
            // recréation en rafale : une glycémie ancienne rend l'activité périmée dès sa création.
            return foreground && age >= minRecreationAge ? .recreate : .update
        case .ended, .dismissed, .absent:
            return foreground ? .recreate : .keep
        }
    }
}
