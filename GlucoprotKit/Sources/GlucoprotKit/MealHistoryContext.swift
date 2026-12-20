import SwiftUI

/// Aide à la lecture du journal local. Ne rapproche ni les doses ni les commandes.
struct MealHistoryContext: View {
    let meals: [Meal]
    let reference: Date
    var excluded: UUID? = nil
    var editor = false
    var draftGrams: Double? = nil

    static func nearby(_ meals: [Meal], at date: Date, excluding id: UUID?, editor: Bool) -> [Meal] {
        meals.filter {
            $0.id != id && $0.loopWithoutDose != true && $0.carbs.isFinite && $0.carbs > 0
                && (editor || $0.date <= date)
                && abs($0.date.timeIntervalSince(date)) <= LateMealPolicy.sameMealWindow
        }.sorted { $0.date > $1.date }
    }

    var body: some View {
        let entries = Self.nearby(meals, at: reference, excluding: excluded, editor: editor)
        #if targetEnvironment(simulator)
        if !editor {
            MealPhotoReviewPreview(entries: entries, draftGrams: draftGrams)
                .id(entries.map { $0.id })
        }
        #endif
        if !entries.isEmpty {
            DisclosureGroup("Saisies proches dans le journal (\(entries.count))") {
                ForEach(entries) { meal in
                    HStack {
                        Text(meal.date.formatted(date: .abbreviated, time: .shortened))
                        Text(meal.resolvedMoment.title)
                        Spacer()
                        Text("\(meal.carbs.fr()) g")
                    }
                    .font(.footnote)
                }
                Text("Ces horaires ne prouvent pas qu’il s’agit du même repas. Les bolus de correction ne figurent pas dans cette liste.")
                    .font(.footnote)
            }
            Text(editor
                ? "Une nouvelle saisie s’ajoute aux glucides saisis manuellement. Le repas déjà enregistré reste visible dans Journée."
                : "La photo ajoute un aliment au brouillon. Elle ne modifie pas une saisie manuelle antérieure.")
                .font(.footnote)
        }
    }
}

#if targetEnvironment(simulator)
/// Revue sans écriture, sans proposition et sans liaison avec la commande.
struct MealPhotoReviewState {
    func comparison(in entries: [Meal], draft: Double?) -> String? {
        guard choice == .update, let selected, let draft, draft.isFinite, draft >= 0 else { return nil }
        let matches = entries.filter { $0.id == selected }
        guard matches.count == 1, let grams = matches.first?.carbs, grams.isFinite, grams > 0 else { return nil }
        return "Glucides enregistrés  \(grams.fr()) g\nBrouillon actuel  \(draft.fr()) g"
    }
    enum Choice { case update, separate }
    private(set) var choice: Choice?
    private(set) var selected: UUID?
    mutating func choose(_ next: Choice?) { choice = next; selected = nil }
    mutating func select(_ id: UUID, in entries: [Meal]) {
        selected = choice == .update && entries.filter { $0.id == id }.count == 1 ? id : nil
    }
}

struct MealPhotoReviewPreview: View {
    let entries: [Meal]
    var draftGrams: Double? = nil
    @State var review = MealPhotoReviewState()
    private var choice: MealPhotoReviewState.Choice? { review.choice }
    private var selected: UUID? { review.selected }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Photo et prébolus · Simulation").font(.headline)
            Text("Ces choix ne changent ni le journal ni le calcul affiché.").font(.footnote)
            Button("Je complète ou corrige un repas déclaré") {
                review.choose(.update)
            }
            Button("Il s’agit d’un nouveau repas") {
                review.choose(.separate)
            }
            if choice == .update {
                if entries.isEmpty {
                    Text("Aucun repas proche identifié. Le rapprochement reste impossible.")
                } else if selected == nil {
                    Text("Quel repas souhaites-tu revoir ?")
                } else {
                    Text("Repas sélectionné").font(.subheadline.bold())
                }
                ForEach(entries) { meal in
                    Button {
                        review.select(meal.id, in: entries)
                    } label: {
                        Label("\(meal.resolvedMoment.title) · \(meal.date.formatted()) · \(meal.carbs.fr()) g",
                              systemImage: selected == meal.id ? "checkmark.circle.fill" : "circle")
                    }
                }
                if let comparison = review.comparison(in: entries, draft: draftGrams) {
                    Text(comparison).font(.body.monospacedDigit())
                    Text("Le brouillon ne remplace pas le repas enregistré. Le calcul ci-dessous traite le brouillon comme une nouvelle saisie. Il ne représente pas un complément. La délivrance du prébolus reste à vérifier.")
                }
            } else if choice == .separate {
                Text("Ce repas reste distinct. Aucune saisie antérieure n’est remplacée.")
            }
            if choice != nil {
                Text("Une correction isolée, un goûter ou un apéritif ne sont jamais rattachés automatiquement.").font(.footnote)
                Button("Annuler le choix") { review.choose(nil) }
            }
        }
        .buttonStyle(.borderless)
    }
}
#endif
