// Choix d’un aliment et de sa quantité (sorti de MealView.swift).
import SwiftUI
import UserNotifications

/// Choix « g » (« cl » pour une boisson) ou unité (« pièce », « verre »…) ; convertit la quantité au changement.
struct ModeMenu: View {
    let food: Food
    @Binding var quantity: Double
    @Binding var mode: QuantityMode

    var body: some View {
        if food.canCount, let unit = food.unit {
            Picker("Unité", selection: Binding(
                get: { mode },
                set: { newMode in
                    quantity = food.convert(quantity, from: mode, to: newMode)
                    mode = newMode
                }
            )) {
                Text(food.displayUnit(.grams)).tag(QuantityMode.grams)
                Text(unit.pluralized(for: quantity)).tag(QuantityMode.units)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        } else {
            Text(food.displayUnit(.grams))
                .foregroundStyle(.secondary)
        }
    }
}

struct PotassiumBadge: View {
    var body: some View {
        Text("K+")
            .font(.caption2.bold())
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .foregroundStyle(.white)
            .background(.orange, in: Capsule())
            .accessibilityLabel("Très riche en potassium")
    }
}

/// Choix d'un aliment par catégorie (ou par recherche), puis de la quantité.
struct FoodPicker: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var creating = false
    @State private var scanning = false
    var startWithPhoto = false
    @State private var didStartPhoto = false
    @State private var photographing = false
    @State private var searchingWeb = false
    /// Produit tout juste scanné : on enchaîne directement sur sa quantité.
    @State private var scanned: Food?
    @State private var path = NavigationPath()
    let onPick: (Food, Double, QuantityMode) -> Void

    static func opensPhoto(available: Bool, shortcut: Bool, alreadyOpened: Bool) -> Bool {
        available && (!shortcut || !alreadyOpened)
    }

    private func openPhoto(shortcut: Bool) {
        guard Self.opensPhoto(available: FoodPhotoView.available(store.settings),
                              shortcut: shortcut, alreadyOpened: didStartPhoto) else { return }
        didStartPhoto = true
        photographing = true
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if search.isEmpty {
                    Section {
                        Button {
                            scanning = true
                        } label: {
                            Label("Scanner un produit", systemImage: "barcode.viewfinder")
                        }
                        Button {
                            openPhoto(shortcut: false)
                        } label: {
                            Label("Photographier un aliment ou un plat", systemImage: "camera.fill")
                        }
                        .disabled(!FoodPhotoView.available(store.settings))
                        Button {
                            searchingWeb = true
                        } label: {
                            Label("Chercher sur Internet", systemImage: "globe")
                        }
                    }
                    if !store.favorites.isEmpty {
                        Section {
                            ForEach(store.favorites) { food in
                                FoodLink(food: food)
                            }
                        } header: {
                            Label("Favoris", systemImage: "star.fill")
                        }
                    }
                    Section("Catégories") {
                        ForEach(store.foodsByCategory(matching: "")) { group in
                            NavigationLink(value: group.category) {
                                HStack {
                                    Text(group.category.emoji)
                                    Text(group.category.label)
                                    Spacer()
                                    Text("\(group.foods.count)")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else {
                    let results = store.searchResults(search)
                    let groups = results.groups
                    // Aliments frais (table Ciqual) avant les produits scannés ou saisis.
                    if !results.fresh.isEmpty {
                        Section {
                            ForEach(results.fresh) { food in
                                FoodLink(food: food)
                            }
                        } header: {
                            Label("Frais (Ciqual)", systemImage: "leaf.fill")
                        } footer: {
                            Text("Valeurs de la table officielle \(FreshFoods.shortSource) pour 100 g. Choisis la forme mangée (crue, cuite à l'eau, vapeur…).")
                        }
                    }
                    ForEach(groups) { group in
                        Section(group.category.label) {
                            ForEach(group.foods) { food in
                                FoodLink(food: food)
                            }
                        }
                    }
                    Section {
                        Button {
                            searchingWeb = true
                        } label: {
                            Label("Chercher « \(search) » sur Internet", systemImage: "globe")
                        }
                    } footer: {
                        if groups.isEmpty && results.fresh.isEmpty {
                            Text("Pas dans tes aliments : l'app peut trouver ses valeurs sur Internet et l'enregistrer.")
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Rechercher un aliment")
            .navigationTitle("Ajouter un aliment")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: FoodCategory.self) { category in
                List {
                    ForEach(store.foodsByCategory(matching: "").first { $0.category == category }?.foods ?? []) { food in
                        FoodLink(food: food)
                    }
                }
                .navigationTitle(category.label)
                .navigationBarTitleDisplayMode(.inline)
            }
            .navigationDestination(for: Food.self) { food in
                QuantityEntry(food: food) { quantity, mode in
                    store.keepFreshFood(food)
                    onPick(food, quantity, mode)
                    dismiss()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        creating = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $creating) {
                FoodEditor(food: Food(name: search, carbs: 0, protein: 0))
            }
            .sheet(isPresented: $scanning, onDismiss: {
                if let scanned {
                    path.append(scanned)
                    self.scanned = nil
                }
            }) {
                ProductScanView { scanned = $0 }
            }
            .onAppear {
                if startWithPhoto { openPhoto(shortcut: true) }
            }
            .sheet(isPresented: $photographing, onDismiss: {
                if let scanned {
                    path.append(scanned)
                    self.scanned = nil
                }
            }) {
                FoodPhotoView { scanned = $0 }
            }
            .sheet(isPresented: $searchingWeb, onDismiss: {
                if let scanned {
                    path.append(scanned)
                    self.scanned = nil
                }
            }) {
                FoodWebSearchView(query: search) { scanned = $0 }
            }
        }
    }
}

struct FoodLink: View {
    let food: Food

    var body: some View {
        NavigationLink(value: food) {
            FoodRow(food: food)
        }
        .swipeActions(edge: .leading) {
            FavoriteButton(food: food)
        }
    }
}

/// Ajoute ou retire un aliment des favoris (action de balayage).
struct FavoriteButton: View {
    @Environment(Store.self) private var store
    let food: Food

    var body: some View {
        let favorite = store.isFavorite(food)
        Button {
            store.toggleFavorite(food)
        } label: {
            Label(favorite ? "Retirer des favoris" : "Favori", systemImage: favorite ? "star.slash" : "star.fill")
        }
        .tint(.yellow)
    }
}

/// Saisie de la quantité d'un aliment, en grammes ou en nombre.
struct QuantityEntry: View {
    @Environment(Store.self) private var store
    let food: Food
    let onAdd: (Double, QuantityMode) -> Void
    @State private var quantity: Double
    @State private var mode: QuantityMode
    @FocusState private var focused: Bool

    init(food: Food, onAdd: @escaping (Double, QuantityMode) -> Void) {
        self.food = food
        self.onAdd = onAdd
        _mode = State(initialValue: food.defaultMode)
        _quantity = State(initialValue: food.defaultQuantity(food.defaultMode))
    }

    private var item: MealItem { food.item(quantity: quantity, mode: mode) }

    var body: some View {
        Form {
            Section {
                if food.canCount, let unit = food.unit {
                    Picker("Saisie", selection: Binding(
                        get: { mode },
                        set: { newMode in
                            quantity = food.convert(quantity, from: mode, to: newMode)
                            mode = newMode
                        }
                    )) {
                        Text("En nombre").tag(QuantityMode.units)
                        Text(food.isDrink ? "En cl" : "En grammes").tag(QuantityMode.grams)
                    }
                    .pickerStyle(.segmented)

                    if mode == .units {
                        Stepper(value: $quantity, in: 0...100, step: 1) {
                            HStack {
                                TextField("0", value: $quantity, format: .number)
                                    .selectsAllOnFocus()
                                    .keyboardType(.decimalPad)
                                    .frame(width: 60)
                                    .focused($focused)
                                Text(unit.pluralized(for: quantity))
                            }
                        }
                    }
                }
                if mode == .grams {
                    HStack {
                        Text(food.isDrink ? "Volume" : "Poids")
                        Spacer()
                        TextField("0", value: $quantity.displayed(for: food, mode: mode), format: .number)
                            .selectsAllOnFocus()
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                            .focused($focused)
                        Text(food.displayUnit(.grams))
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                if mode == .units, let unitGrams = food.unitGrams, let unit = food.unit {
                    Text("1 \(unit) ≈ \(food.amountText(grams: unitGrams, digits: 0)), soit ≈ \(food.amountText(grams: item.grams, digits: 0)) au total.")
                }
            }

            Section("Apport") {
                LabeledContent("Glucides", value: "\(item.carbs.fr()) g")
                LabeledContent("Protéines", value: "\(item.protein.fr()) g")
                LabeledContent("Sel", value: "\(item.salt.fr(2)) g")
                LabeledContent("Calories", value: item.kcal.map { "\($0.fr(0)) kcal" } ?? "inconnues")
                if food.potassiumRich {
                    Label("Très riche en potassium : à consommer avec modération.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Button {
                    onAdd(quantity, mode)
                } label: {
                    Label("Ajouter au repas", systemImage: "plus.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(quantity <= 0)
            }
        }
        .navigationTitle(food.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                let favorite = store.isFavorite(food)
                Button {
                    store.toggleFavorite(food)
                } label: {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .foregroundStyle(.yellow)
                }
                .accessibilityLabel(favorite ? "Retirer des favoris" : "Ajouter aux favoris")
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("OK") { focused = false }
            }
        }
    }
}
