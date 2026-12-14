import Foundation

/// Fusion pure des analyses de photos d'un repas (v99 points 7, 8 et 9) : une nouvelle vue du même plat remplace
/// l'analyse de ce plat, un autre plat s'ajoute. Évite tout double comptage des glucides.
enum PlateViewKind: Equatable {
    /// « Même plat, autre vue » (défaut juste après une photo).
    case sameDish
    /// « Autre plat du repas » : entrée, dessert…
    case otherDish
}

struct PlateEvidence: Equatable {
    /// Aliments par plat, dans l'ordre des plats.
    private(set) var dishes: [[PlateEstimate.Item]] = []

    var items: [PlateEstimate.Item] { dishes.flatMap { $0 } }

    /// Glucides totaux (g) : somme des plats, chaque plat compté une seule fois.
    var carbs: Double { items.reduce(0) { $0 + $1.grams * $1.carbsPer100g / 100 } }

    /// Intègre une analyse. `sameDish` remplace la dernière ; sans plat précédent, c'est un ajout.
    mutating func apply(_ analysis: [PlateEstimate.Item], kind: PlateViewKind) {
        switch kind {
        case .sameDish where !dishes.isEmpty:
            dishes[dishes.count - 1] = analysis
        default:
            dishes.append(analysis)
        }
    }
}
