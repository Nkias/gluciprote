import Foundation

/// Un épisode récent peut être terminé. Le cumul envoyé ne prouve pas la délivrance.
enum MealEpisodeNotice {
    static func text(sent: Double, active: Bool) -> String {
        let title = active ? "Repas automatique en cours." : "Repas automatique récent, désormais terminé."
        return "\(title) Loop indique avoir envoyé \(sent.fr(2)) U. Ce chiffre ne confirme ni la quantité délivrée ni le rattachement de la photo à ce repas. Au-dessus du calcul, Loop demandera une confirmation."
    }
}
