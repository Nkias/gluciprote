import SwiftUI

/// Résultat d'une analyse de photo, prêt à entrer dans le repas (v99 points 6, 7, 8 et 12).
struct PlateApplication {
    var kind: PlateViewKind
    /// Photos du plat analysé (toutes ses vues, envoyées dans une seule demande).
    var photos: [Data]
    var estimate: PlateEstimate
    var lines: [(food: Food, quantity: Double, mode: QuantityMode)]
}

/// Ce que les photos ont mis dans le repas en cours, plat par plat. Une nouvelle vue du même plat remplace ses aliments
/// et ses photos, un autre plat s'ajoute : les glucides ne sont jamais comptés deux fois.
struct PlateMealBuffer {
    struct Dish: Equatable {
        var photos: [Data]
        var estimate: PlateEstimate
        var itemIDs: [UUID]
    }

    private(set) var dishes: [Dish] = []

    var isEmpty: Bool { dishes.isEmpty }
    var photos: [Data] { dishes.flatMap(\.photos) }

    /// Estimation de tout le repas, pour l'enregistrement : aliments de tous les plats, remarques à la suite.
    var estimate: PlateEstimate? {
        guard !dishes.isEmpty else { return nil }
        return PlateEstimate(items: dishes.flatMap(\.estimate.items),
                             notes: dishes.map(\.estimate.notes).filter { !$0.isEmpty }.joined(separator: " "))
    }

    /// Intègre l'analyse d'un plat. Rend les identifiants des aliments du plat remplacé, à retirer du repas
    /// (vide pour un autre plat, ou sans plat précédent).
    mutating func apply(_ kind: PlateViewKind, photos: [Data], estimate: PlateEstimate, newIDs: [UUID]) -> Set<UUID> {
        let dish = Dish(photos: photos, estimate: estimate, itemIDs: newIDs)
        if kind == .sameDish, !dishes.isEmpty {
            let removed = Set(dishes[dishes.count - 1].itemIDs)
            dishes[dishes.count - 1] = dish
            return removed
        }
        dishes.append(dish)
        return []
    }
}

/// Choix proposé après une photo : la suivante montre le même plat (défaut) ou un autre plat du repas.
struct PlateViewChoiceSection: View {
    @Binding var choice: PlateViewKind
    var onTakePhoto: () -> Void

    var body: some View {
        Section {
            Picker("Photo suivante", selection: $choice) {
                Text("Même plat, autre vue").tag(PlateViewKind.sameDish)
                Text("Autre plat du repas").tag(PlateViewKind.otherDish)
            }
            .pickerStyle(.segmented)
            Button(action: onTakePhoto) {
                Label("Prendre une autre photo", systemImage: "camera")
            }
            .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
        } footer: {
            Text(choice == .sameDish
                 ? "Les photos du même plat repartent ensemble dans une seule analyse, qui remplace la liste ci-dessus."
                 : "Un autre plat (entrée, dessert) est analysé à part et s'ajoute au repas.")
        }
    }
}
