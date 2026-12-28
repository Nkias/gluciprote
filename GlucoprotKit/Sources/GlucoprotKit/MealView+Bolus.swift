// Écran Repas : nutriments, bolus et bouton d’enregistrement (sorti de MealView.swift).
import SwiftUI
import UserNotifications

extension MealView {
    var nutrientsSection: some View {
        Section("Glucides, protéines et calories") {
            HStack(spacing: 8) {
                StatTile(title: "Glucides", value: "\(totalCarbs.fr()) g", foreground: Theme.carbs, background: Theme.carbsSoft)
                StatTile(title: "Protéines", value: "\(totalProtein.fr()) g", foreground: Theme.protein, background: Theme.proteinSoft)
                StatTile(
                    title: "Calories",
                    value: totalKcal.fr(0),
                    detail: mealItems.contains { $0.kcal == nil } ? "au moins" : "kcal",
                    foreground: Theme.kcal,
                    background: Theme.kcalSoft,
                    icon: .eaten
                )
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            LabeledContent("Sel", value: "\(totalSalt.fr(2)) g")
        }
    }

    /// Une pompe est connectée dans Loop : Loop calcule et envoie le bolus.
    var pumpConnected: Bool { loop?.isPumpConfigured ?? false }
    /// Le bolus part à la pompe via Loop. Au stylo, il n'y va jamais : il est seulement noté dans Loop.
    var usesPump: Bool { bolusAction(route: bolusRoute, pumpConfigured: pumpConnected) == .presentPump }
    var usesPen: Bool { pumpConnected && bolusRoute == .pen }

    var bolusSection: some View {
        let settings = store.settings
        let digits = settings.bolusDigits
        // Carte sombre pour le bolus ; en hypo ou en resucrage, la carte reste claire pour la démarche.
        let hero = glucose != nil && !(result.isLowGlucose || resugar)
        return Section {
            Group {
            if let glucose {
                if result.isLowGlucose || resugar {
                    ResugarPrediction(
                        glucose: glucose,
                        carbs: totalCarbs,
                        // Pas une dose : mieux vaut l'estimation que rien, sinon le sucre conseillé serait trop faible.
                        insulinOnBoard: activeReading?.value,
                        isHypo: result.isLowGlucose
                    )
                    // Le sucre ou la collation s'ajoutent d'ici, sans remonter à la liste des aliments.
                    Button {
                        showingPicker = true
                    } label: {
                        Label(items.isEmpty ? "Ajouter le sucre ou la collation" : "Ajouter un aliment", systemImage: "plus")
                    }
                    .buttonStyle(SoftButtonStyle())
                    if resugar && !result.isLowGlucose {
                        Button {
                            resugar = false
                        } label: {
                            Label("Annuler le resucrage", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    OverlineText("Bolus à faire")
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(result.total.fr(digits))
                            .font(.system(size: 56, weight: .heavy, design: .rounded))
                            .foregroundStyle(result.isWithheld ? Theme.danger : Color.primary)
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                        Text("U")
                            .font(.title2.bold())
                            .foregroundStyle(hero ? Theme.heroMuted : Theme.muted)
                    }
                }
                .padding(.vertical, 6)

                if result.isBelowSuspendThreshold, let threshold = settings.suspendThreshold {
                    Label("Glycémie sous ton seuil de sécurité (\(settings.formatGlucose(threshold))) : pas de bolus, comme dans Loop. Attends qu'elle remonte.", systemImage: "hand.raised.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                }
                LabeledContent("Bolus repas (\(totalCarbs.fr()) g ÷ \(settings.carbRatioText(at: .now)))", value: "\(result.mealBolus.fr(2)) U")
                LabeledContent(
                    "Correction (\(glucose.fr(settings.glucoseUnit.fractionDigits)) → cible \(settings.targetGlucose.fr(settings.glucoseUnit.fractionDigits)))",
                    value: "\(result.correction >= 0 ? "+" : "")\(result.correction.fr(2)) U"
                )
                if let insulinOnBoard {
                    LabeledContent(pumpConnected ? "Insuline active (Loop)" : "Insuline active (bolus enregistrés)", value: "−\(result.deductedInsulin.fr(2)) U")
                    if result.carbsOnBoard >= 1 && insulinOnBoard > result.deductedInsulin + 0.05 {
                        Text("\(insulinOnBoard.fr(2)) U encore actives, dont \((insulinOnBoard - result.deductedInsulin).fr(2)) U couvrent les \(result.carbsOnBoard.fr(0)) g du repas précédent encore en absorption : elles ne sont pas déduites.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Label(usesPump ? "Insuline active inconnue : aucune dose n'est proposée."
                          : "Insuline active inconnue : un bolus récent n'est pas déduit.", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }

                if !result.isWithheld, !items.isEmpty,
                   let insulinOnBoard, let predicted = BolusCalculator.predictedGlucose(
                       from: glucose, carbs: totalCarbs, bolus: result.total,
                       insulinOnBoard: insulinOnBoard, settings: settings, at: .now) {
                    LabeledContent("Glycémie estimée après le repas") {
                        Text(settings.formatGlucose(max(0, predicted)))
                            .bold()
                            .foregroundStyle(hero ? Theme.heroAccent : Color.secondary)
                    }
                    .font(.subheadline)
                }

                if let timing = bolusTiming {
                    BolusTimingView(timing: timing, settings: settings, hero: hero)
                }

                if pumpConnected && !result.isWithheld {
                    Picker("Bolus", selection: $bolusRoute) {
                        Text("Pompe").tag(BolusRoute.pump)
                        Text("Stylo").tag(BolusRoute.pen)
                    }
                    .pickerStyle(.segmented)
                }

                if !result.isWithheld && (!usesPump || !items.isEmpty) {
                    // Prérempli avec le calcul, modifiable : sans pompe, c'est la dose réellement injectée
                    // qui est enregistrée ; avec pompe, celle qui est préremplie dans Loop avant l'envoi.
                    HStack {
                        Text(usesPump ? "Bolus à envoyer" : "Bolus injecté")
                            .font(.headline)
                        Spacer()
                        TextField("0", value: Binding(
                            get: { doneBolus ?? result.total },
                            set: { doneBolus = $0 }
                        ), format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .font(.title3.bold())
                            .frame(width: 80)
                            .focused($keyboardFocused)
                        Text("U").foregroundStyle(.secondary)
                    }
                    if result.isCapped, let maximum = settings.maxBolus {
                        Label("Calcul ramené au bolus maximal (\(maximum.fr(2)) U), comme dans Loop.", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if let doneBolus, let maximum = settings.maxBolus, doneBolus > maximum + 0.001 {
                        Label(usesPump
                              ? "Au-dessus du bolus maximal (\(maximum.fr(2)) U) : Loop le refusera."
                              : "Au-dessus du bolus maximal (\(maximum.fr(2)) U) : vérifie la dose avant d'injecter.",
                              systemImage: "exclamationmark.octagon.fill")
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                    if let doneBolus, abs(doneBolus - result.total) > 0.001 {
                        Button("Reprendre le bolus calculé (\(result.total.fr(digits)) U)") {
                            self.doneBolus = nil
                        }
                        .font(.footnote)
                    }
                }

                // Visible aussi pendant le resucrage, pour le couper. En hypo, pas de choix : jamais de bolus.
                if !result.isLowGlucose {
                    Toggle("Resucrage (pas de bolus)", isOn: $resugar)
                }
            } else {
                Label("Saisis ta glycémie en haut de l'écran (ou attends la mesure du capteur) : le bolus se calcule toujours à partir de ta glycémie actuelle.", systemImage: "drop.triangle")
                    .foregroundStyle(.orange)
            }
            }
            .heroRows(hero)
            #if !targetEnvironment(simulator)
            if usesPump && !items.isEmpty {
                MealHistoryContext(meals: store.meals, reference: .now)
            }
            #endif
            if usesPump && insulinOnBoard != nil && activeReading?.usesEstimate == true {
                Label("Le calcul utilise une estimation locale de l’insuline active à partir des repas enregistrés.", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
            if usesPump && insulinOnBoard == nil {
                Label("Insuline active inconnue : elle n'est jamais comptée comme nulle, donc aucune dose n'est proposée. Attends quelques minutes, ou mesure ta glycémie au doigt et saisis toi-même la dose. Les glucides seront enregistrés.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            if usesPump, let sent = loop?.recentAutomaticMealUnits, sent > 0 {
                Label(MealEpisodeNotice.text(sent: sent, active: loop?.enteredMealActiveEpisode == true),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                if !items.isEmpty, !result.isWithheld {
                    Text("Détail du calcul : \(result.breakdown).")
                        .font(.footnote.monospacedDigit())
                }
                if items.isEmpty {
                    // Repas pas encore défini : le reste part sur une estimation, corrigée ensuite ici.
                    Button {
                        loop?.presentAutoMealRemainder()
                    } label: {
                        Label("Repas pas encore défini ? Envoyer le reste", systemImage: "paperplane.fill")
                    }
                }
                if usesPump, !items.isEmpty, let excess = result.excessUnits {
                    excessCard(excess)
                }
            }
        } header: {
            Text("Bolus")
        } footer: {
            let basal = settings.basalReminder.trimmingCharacters(in: .whitespaces)
            Text("Bolus = glucides ÷ ratio + (glycémie − cible) ÷ sensibilité − insuline active, arrondi à \(settings.bolusStep.fr(3)) U inférieur.\(basal.isEmpty ? "" : "\nBasale en cours : \(basal).")\n\(loop == nil ? "" : "Réglages : roue dentée en haut.\n")"
                 + (usesPen
                    ? "Stylo : « Bolus injecté » est gardé dans Gluciprote (les glucides partent dans Loop), jamais envoyé à la pompe ni noté dans Loop.\nSi la pompe tourne encore, suspends sa basale."
                    : pumpConnected
                    ? "Pompe connectée : « Faire le bolus avec Loop » ouvre Loop avec « Bolus à envoyer » prérempli.\nLoop affiche aussi sa propre recommandation ; la dose part à la pompe après ta confirmation."
                    : loop == nil
                        ? "« Bolus injecté » reprend le calcul : corrige-le si tu injectes une autre dose.\nC'est lui qui est enregistré, affiché dans Suivi et compté dans l'insuline active."
                        : "« Bolus injecté » reprend le calcul : corrige-le si tu injectes une autre dose.\nC'est lui qui est enregistré, affiché dans Suivi, compté dans l'insuline active. Loop ne reçoit que les glucides : la dose n'y entre que par la pompe."))
        }
    }

    var saveSection: some View {
        Section {
            // V104 : au-dessus du bouton. `AnyView` : la taille ne s'ajoute pas à la pile.
            if splitOffered, let loop {
                AnyView(MealSplitPicker(choice: $mealSplit, minutes: $squareMinutes, units: chosenBolus,
                                        carbs: totalCarbs, bridge: loop))
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
            }

            Button(action: save) {
                Label(saveTitle, systemImage: usesPump && !items.isEmpty && !result.isWithheld ? "drop.fill" : "square.and.arrow.down")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(sending || glucoseEntry.value != nil || enteredDelivery.seconds != nil || (items.isEmpty && !hasManualGlucose && injectedBolus == 0) || (!items.isEmpty && glucose == nil && store.settings.tracksGlucose))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            if glucoseEntry.value != nil {
                Text("Valide ou annule d'abord la glycémie que tu as tapée.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .listRowBackground(Color.clear)
            } else if items.isEmpty && !hasManualGlucose && injectedBolus == 0 {
                Text("Ajoute un aliment pour enregistrer le repas.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            } else if !items.isEmpty && glucose == nil && store.settings.tracksGlucose {
                Text("Indique ta glycémie pour calculer le bolus et enregistrer le repas.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .listRowBackground(Color.clear)
            }

            if !items.isEmpty {
                Button {
                    templateName = moment.label
                    namingTemplate = true
                } label: {
                    Label("Garder comme favori", systemImage: "star")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SoftButtonStyle())
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
            }
        }
    }
}
