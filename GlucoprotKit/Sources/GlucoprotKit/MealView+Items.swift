// Écran Repas : actions de Loop, aliments et favoris (sorti de MealView.swift).
import SwiftUI
import UserNotifications

extension MealView {
    /// Bolus et suspension : faits dans Loop (redirection, pas de doublon). Insuline active en dessous.
    var loopActionsSection: some View {
        Section {
            if let loop {
                HStack(spacing: 10) {
                    Button {
                        loop.presentCorrectionBolus()
                    } label: {
                        Label("Faire un bolus", systemImage: "syringe").frame(maxWidth: .infinity)
                    }
                    Button {
                        navigation.tab = .loop
                    } label: {
                        Label("Suspension", systemImage: "pause.circle").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(SoftButtonStyle())
                .font(.subheadline)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            }
            if let loop {
                if let since = sensorFaultySince {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Capteur déclaré défaillant depuis \(since.formatted(date: .omitted, time: .shortened)) · boucle ouverte", systemImage: "sensor.tag.radiowaves.forward.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                        Text("Aucun bolus ni basale automatique, capteur ignoré. Saisis ta glycémie au doigt : elle sert 15 min pour calculer une dose. Quand le capteur remarche, la boucle « \(loop.modeAfterSensorFault) » reprend.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        AnyView(manualGlucoseEntry)
                        Button("Le capteur remarche") {
                            loop.setSensorFaulty(false)
                            sensorFaultySince = loop.sensorFaultySince
                            expiredManualGlucoseAt = nil
                            // Retour au capteur : sa mesure reprend la place de la saisie au doigt.
                            glucoseIsManual = false
                            fillGlucoseFromSensor()
                        }
                        .buttonStyle(SoftButtonStyle(filled: true))
                    }
                } else {
                    if asksFingerGlucose {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Insuline active inconnue depuis plusieurs minutes : mesure ta glycémie au doigt. La dose reste à saisir toi-même.",
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.red)
                            AnyView(manualGlucoseEntry)
                        }
                    }
                    Button {
                        confirmingSensorFault = true
                    } label: {
                        Label("Signaler un capteur défaillant", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(.bordered)
                    .tint(.primary)
                }
            }
            LabeledContent(activeReading?.usesEstimate == true ? "Insuline active estimée" : "Insuline active") {
                Text(insulinOnBoard.map { "\(ActiveInsulinDisplay.shown($0).fr(2)) U" } ?? "—")
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
            }
        } footer: {
            if loop != nil {
                Text("Le bolus et la suspension se font dans Loop : ces boutons y renvoient.")
            }
        }
    }

    var itemsSection: some View {
        Section {
            ForEach($items) { $draft in
                let item = draft.item
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(draft.food.name)
                            .font(.headline)
                        if draft.food.potassiumRich {
                            PotassiumBadge()
                        }
                        if draft.food.plausibilityIssue != nil {
                            DoubtfulBadge()
                        }
                        Spacer()
                        TextField("0", value: $draft.quantity.displayed(for: draft.food, mode: draft.mode), format: .number)
                            .selectsAllOnFocus()
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 56)
                            .focused($keyboardFocused)
                        ModeMenu(food: draft.food, quantity: $draft.quantity, mode: $draft.mode)
                    }
                    MacroPills(
                        carbs: item.carbs,
                        protein: item.protein,
                        kcal: item.kcal,
                        note: draft.mode == .units ? "≈ \(draft.food.amountText(grams: item.grams, digits: 0))" : nil
                    )
                    Button("Changer d'aliment") { replacingItem = draft.id }
                        .font(.caption.bold())
                        .buttonStyle(.borderless)
                }
                .padding(.vertical, 2)
            }
            .onDelete { items.remove(atOffsets: $0) }

            HStack(spacing: 10) {
                Button {
                    showingPicker = true
                } label: {
                    Label("Ajouter", systemImage: "plus")
                }
                .buttonStyle(SoftButtonStyle())
                // Assiette entière (v99 points 6 à 8 et 31 à 33), jamais la fiche d'un aliment : elle reste dans « Ajouter ».
                Button {
                    switch PlatePhotoButtonState.current(settings: store.settings).tap {
                    case .chooseSource: choosingPlateSource = true
                    case .explainNeedsAI: plateNeedsAI = true
                    case nil: break
                    }
                } label: {
                    Label("Photo assiette", systemImage: "camera.fill")
                }
                .buttonStyle(SoftButtonStyle(filled: true))
                .disabled(PlatePhotoButtonState.current(settings: store.settings).tap == nil)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Aliments")
        } footer: {
            if !items.isEmpty {
                Text("Total du repas : \(totalCarbs.fr()) g glucides · \(totalProtein.fr()) g protéines · \(totalFat.fr()) g lipides")
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
            }
        }
    }

    /// Aliments du repas dont la fiche est incohérente, avec le premier problème de chacune.
    var doubtfulItems: [DoubtfulFood] {
        var seen = Set<UUID>()
        return items.compactMap { draft in
            guard let issue = draft.food.plausibilityIssue, seen.insert(draft.food.id).inserted else { return nil }
            return DoubtfulFood(id: draft.food.id, name: draft.food.name, issue: issue)
        }
    }

    /// Alerte rouge, juste au-dessus du bolus : rien n'est corrigé ni bloqué, il faut vérifier.
    var doubtfulSection: some View {
        Section {
            ForEach(doubtfulItems) { doubtful in
                VStack(alignment: .leading, spacing: 4) {
                    Label(doubtful.name, systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                    Text(doubtful.issue.mealWarning)
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Theme.danger)
            }
            .listRowBackground(Theme.dangerSoft)
        } footer: {
            Text("Le bolus ci-dessous compte les valeurs de la fiche telles quelles. Corrige-la dans Aliments, ou remplace l'aliment par sa version fraîche (Ciqual) dans la recherche.")
        }
    }

    var favoritesSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(store.favorites) { food in
                        Button {
                            addWithDefaultQuantity(food)
                        } label: {
                            VStack(spacing: 2) {
                                Text(food.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(food.defaultQuantityText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 12)
                            .background(Theme.neutralSoft, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Label("Favoris", systemImage: "star.fill")
        } footer: {
            Text("Touche un favori pour l'ajouter avec ta quantité habituelle. Tu peux la modifier ensuite dans la liste.")
        }
    }

    func addWithDefaultQuantity(_ food: Food) {
        let mode = food.defaultMode
        items.append(DraftItem(food: food, quantity: food.defaultQuantity(mode), mode: mode))
    }

    func itemSummary(_ item: MealItem, mode: QuantityMode) -> String {
        var text = "\(item.carbs.fr()) g glucides · \(item.protein.fr()) g protéines"
        if let kcal = item.kcal {
            text += " · \(kcal.fr(0)) kcal"
        }
        if mode == .units {
            text += " · ≈ \(item.grams.fr(0)) g"
        }
        return text
    }
}
