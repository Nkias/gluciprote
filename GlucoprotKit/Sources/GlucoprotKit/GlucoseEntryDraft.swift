import Foundation

/// Glycémie en cours de frappe, séparée de la mesure validée (V102, 5.1). Taper « 1 », puis « 12 », puis « 120 » ne
/// déclenche ni alerte d'hypo, ni bouton de pompe, ni calcul : seule la validation transmet la valeur.
struct GlucoseEntryDraft: Equatable {
    private(set) var isPending = false
    private(set) var value: Double?

    /// Champ vidé par l'utilisateur.
    var isCleared: Bool { isPending && value == nil }

    /// Ce que le champ affiche.
    func displayed(confirmed: Double?) -> Double? { isPending ? value : confirmed }

    /// Le champ réécrit parfois la valeur qu'il affiche déjà (fermeture du clavier) : ce n'est pas une frappe.
    mutating func type(_ new: Double?, confirmed: Double?) {
        guard isPending || new != confirmed else { return }
        isPending = true
        value = new
    }

    mutating func take() -> Double? {
        defer { cancel() }
        return value
    }

    mutating func cancel() { self = GlucoseEntryDraft() }
}
