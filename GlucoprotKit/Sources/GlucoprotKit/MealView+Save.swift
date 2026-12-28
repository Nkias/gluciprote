// Écran Repas : enregistrement du repas (sorti de MealView.swift).
import SwiftUI
import UserNotifications

extension MealView {
    /// Dose choisie : celle saisie dans « Bolus injecté » ou « Bolus à envoyer », sinon le calcul ; 0 en hypo ou resucrage.
    var chosenBolus: Double {
        guard glucose != nil, !result.isWithheld else { return 0 }
        return max(0, doneBolus ?? result.total)
    }

    /// Dose injectée au stylo ou directement sur la pompe, enregistrée telle quelle. Avec pompe, c'est Loop qui l'envoie.
    var injectedBolus: Double {
        usesPump ? 0 : chosenBolus
    }

    var saveTitle: String {
        if splitChosen == .duo { return "Lancer le bolus duo (Face ID)" }
        if splitChosen == .square { return "Lancer le bolus carré (Face ID)" }
        if usesPump, loop?.enteredMealClosedLoop == true, !items.isEmpty { return "Enregistrer" }
        if items.isEmpty && injectedBolus > 0 { return "Enregistrer le bolus de correction" }
        if items.isEmpty && !hasManualGlucose { return "Enregistrer le repas" }
        if items.isEmpty { return "Enregistrer la glycémie" }
        if usesPump && !result.isWithheld { return "Faire le bolus avec Loop" }
        return "Enregistrer le repas"
    }

    func save() {
        guard !sending, enteredDelivery.seconds == nil else {
            saveExitMessage = MealStepJournal.recordExit(sending ? .alreadySending : .dosePending)
            return
        }
        MealStepJournal.record("save.start", detail: "\(items.count) aliments, \(totalCarbs.fr()) g")
        // Capteur déclaré défaillant : pas de dose de repas sur une mesure au doigt de plus de 15 min.
        expireManualGlucoseIfNeeded()
        if sensorFaultySince != nil, store.settings.tracksGlucose, !items.isEmpty, glucose == nil {
            saveExitMessage = MealStepJournal.recordExit(.sensorFaultyNoGlucose)
            return
        }
        // Repas préparé : réservé pour cet enregistrement. Déjà enregistré (« J'ai injecté » de l'alerte) ou en
        // cours de l'être : rien n'est envoyé une deuxième fois.
        if let draftID = pendingDraftID, !store.claimDraft(draftID) {
            MealStepJournal.recordExit(.draftAlreadyRecorded)
            reset()
            preparedAlreadyRecorded = true
            return
        }
        // Profil non diabétique : ni bolus ni Loop, le repas est seulement gardé.
        guard store.settings.tracksGlucose else {
            saveMeal(bolus: 0)
            return
        }
        guard !items.isEmpty, let loop else {
            let bolus = injectedBolus
            guard items.isEmpty, bolus > 0, let loop else {
                saveMeal(bolus: bolus)
                return
            }
            // Bolus de correction : gardé dans Gluciprote seulement. Une dose n'entre dans Loop que par la pompe,
            // son journal fait foi : jamais de dose déclarée par Gluciprote.
            saveMeal(bolus: bolus, date: Date.now, injectedByPump: true)
            return
        }
        // V104 : duo et carré, même chemin dans les trois modes de boucle.
        if splitChosen != .normal {
            launchSplitMeal(splitChosen, units: chosenBolus, bridge: loop)
            return
        }
        let carbs = totalCarbs
        let foodType = moment.emoji
        // Même heure dans Loop et dans Gluciprote, même si l'écran de bolus reste ouvert longtemps.
        let date = Date.now
        sending = true
        if usesPump, loop.enteredMealClosedLoop {
            // « Je mange » déjà clos « dose complète » (moins de 3 h) est rouvert pour que cette saisie le reprenne.
            _ = loop.reopenAnnouncedMealForEntry()
            let activeEpisode = loop.enteredMealActiveEpisode
            let episode = activeEpisode ? loop.automaticMealDelivery : nil
            guard !activeEpisode || episode != nil else {
                saveExitMessage = MealStepJournal.recordExit(.loopAutomaticUnavailable)
                sending = false
                loopError = true
                if let pendingDraftID { store.releaseDraft(pendingDraftID) }
                return
            }
            let existing = episode.map { episode in
                store.meals.filter { $0.automaticEpisodeID == episode.episodeID }
            } ?? []
            let action = EnteredMealPolicy.closedLoopAction(
                carbs: carbs, episodeCarbs: existing.map(\.carbs), glucose: glucose, settings: store.settings, date: date,
                resugar: resugar, insulinOnBoard: insulinOnBoard, activeEpisode: activeEpisode,
                alreadySent: loop.recentAutomaticMealUnits)
            let units = chosenBolus
            let typedDose = doneBolus
            Task {
                // R10 : hors épisode, avec une dose, les glucides ne partent dans Loop qu'APRÈS l'admission de la demande
                // par Loop (après les 12 s annulables). Le repas est gardé ici tout de suite, sans lien avec Loop.
                if !activeEpisode, units > 0 {
                    let mealID = UUID()
                    saveMeal(bolus: 0, date: date, loopCarbEntry: nil, injectedByPump: true,
                             id: mealID, automaticEpisodeID: nil, automaticPath: true)
                    guard let meal = store.meals.first(where: { $0.id == mealID }) else { return }
                    showingSaved = false
                    enteredDelivery.start(meal: meal, units: units, carbs: carbs, foodType: foodType, bridge: loop, store: store,
                                          unitsIndicated: EnteredMealPolicy.isUnitsIndicated(typedDose: typedDose))
                    return
                }
                let saved = activeEpisode
                    ? await loop.saveEnteredAutomaticMealCarbs(carbs, date: date, foodType: foodType)
                    : await loop.addCarbs(carbs, date: date, foodType: foodType)
                guard saved.saved, let carbID = saved.carbEntryID else {
                    MealStepJournal.recordExit(.loopRefusedCarbs)
                    sending = false
                    loopError = true
                    if let pendingDraftID { store.releaseDraft(pendingDraftID) }
                    return
                }
                let mealID = UUID()
                saveMeal(bolus: 0, date: date, loopCarbEntry: carbID, injectedByPump: true,
                         id: mealID, automaticEpisodeID: episode?.episodeID, automaticPath: true)
                guard store.meals.contains(where: { $0.id == mealID }) else { return }
                showingSaved = false
                if case .incorporate(let total) = action {
                    let sentBefore = loop.recentAutomaticMealUnits
                    loop.incorporateEnteredMeal(totalUnits: total, mealDate: date, carbEntryID: carbID) { ok in
                        // (V104) Duo ou carré déjà lancé pour ce repas : la raison, pas « aucun envoi de plus prévu ».
                        if ok, let covered = loop.mealCoveredBySplitBolus(carbs: carbs, mealID: carbID) {
                            enteredDelivery.message = EnteredMealPolicy.noInsulinText(reason: covered)
                        } else {
                            // L3-T6 : dose réelle dans le message ; refus = « Rien n'est parti », jamais un succès.
                            enteredDelivery.showTakeover(
                                alreadySent: sentBefore, remainder: loop.enteredRemainderPlan ?? sentBefore.map { max(0, total - $0) },
                                admitted: ok, surplusText: ok ? loop.automaticMealSurplus.map(EnteredMealPolicy.surplusText) : nil,
                                status: { loop.enteredRemainderStatus })
                        }
                        if let delivery = loop.automaticMealDelivery {
                            store.attachAutomaticMealDelivery(episodeID: delivery.episodeID,
                                carbEntryIDs: delivery.carbEntryIDs, deliveredUnits: delivery.deliveredUnits)
                        }
                    }
                } else {
                    enteredDelivery.message = loop.mealCoveredBySplitBolus(carbs: carbs, mealID: mealID)
                        .map { EnteredMealPolicy.noInsulinText(reason: $0) } ?? "Repas enregistré sans dose"
                }
            }
        } else if usesPump && !result.isWithheld {
            // Loop enregistre les glucides et le bolus ; le repas n'est gardé que si Loop a validé.
            let detail = (loop.recentAutomaticMealUnits ?? 0) > 0 ? result.breakdown : nil
            loop.presentBolus(carbs: carbs, bolus: chosenBolus, date: date, foodType: foodType, detail: detail) { bolus, carbEntryID in
                if let bolus {
                    // Dose injectée par la pompe (écran Bolus de Loop) : déjà dans Loop, jamais redéclarée.
                    saveMeal(bolus: bolus, date: date, loopCarbEntry: carbEntryID, injectedByPump: true)
                } else {
                    sending = false
                    if let pendingDraftID { store.releaseDraft(pendingDraftID) }
                }
            }
        } else {
            let bolus = injectedBolus
            Task {
                let result = await loop.addCarbs(carbs, date: date, foodType: foodType)
                guard result.saved else {
                    sending = false
                    loopError = true
                    if let pendingDraftID { store.releaseDraft(pendingDraftID) }
                    return
                }
                // Seuls les glucides partent dans Loop : la dose n'y entre que par la pompe (son journal fait foi).
                saveMeal(bolus: bolus, date: date, loopCarbEntry: result.carbEntryID, injectedByPump: true)
            }
        }
    }

    /// `loopCarbEntry` : l'entrée de glucides créée dans Loop pour ce repas, liée à lui (`LoopMealLog`).
    func saveMeal(bolus: Double, date: Date = .now, loopCarbEntry: UUID? = nil,
                          injectedByPump: Bool = false, id: UUID = UUID(), automaticEpisodeID: UUID? = nil,
                          automaticPath: Bool = false) {
        sending = false
        // Ce qui était affiché au moment d'agir, avant que le repas ne compte dans les glucides actifs.
        let advice = result
        let forecastContext = ForecastJournal.MealContext(insulinOnBoard: insulinOnBoard, carbsOnBoard: advice.carbsOnBoard,
                                                          advisedBolus: advice.total, resugar: advice.isLowGlucose || resugar)
        if let glucose, !glucoseFromSensor, !manualGlucoseLogged {
            store.addManualReading(glucose, unit: store.settings.glucoseUnit)
        }
        manualGlucoseLogged = false
        // Un bolus de correction sans aliment est gardé comme un « repas » vide, pour la journée et le suivi.
        savedGlucoseOnly = items.isEmpty && bolus == 0
        savedMeal = nil
        // Le bolus est considéré comme fait à l'enregistrement : le contrôle Z part de maintenant.
        let delay = Double(bolusTiming?.delayMinutes ?? 0)
        if !items.isEmpty || bolus > 0 {
            let entered = Meal(id: id, date: date, items: mealItems, glucose: glucose, bolus: bolus, moment: moment, byPen: usesPen && bolus > 0 ? true : nil,
                            automaticEpisodeID: automaticEpisodeID, platePhotos: platePhotos.isEmpty ? nil : platePhotos,
                            plateEstimate: plateEstimate)
            // Photos en fichiers à part (V104) ; écriture ratée : elles restent dans le repas.
            let meal = PlatePhotoFiles.externalized(entered, in: PlatePhotoFiles.folder())
            store.commitMeal(meal, inLoop: loop != nil, loopCarbEntry: loopCarbEntry, manualDose: nil,
                             injectedByPump: injectedByPump,
                             forecastContext: forecastContext, delay: delay, monitor: monitor,
                             quantities: items.map { (foodID: $0.food.id, quantity: $0.quantity, mode: $0.mode) },
                             draftID: pendingDraftID)
            savedMeal = meal
            MealStepJournal.record("save.done", detail: "repas \(meal.id.uuidString), \(meal.items.count) aliments")
            // Semi-fermée et fermée : la dose du repas est proposée à valider dans Loop, même si une dose a déjà été
            // notée avec le repas (choix de conception) ; elle est alors rappelée dans le motif.
            // seulement si aucun bolus n'a été fait avec le repas (sinon risque de double dose).
            // (V104) Ni si un duo ou carré a déjà été lancé pour ce repas depuis l'écran Bolus : il devient sa dose.
            let needsDose = !automaticPath && !items.isEmpty && bolus <= 0
                && loop?.mealCoveredBySplitBolus(carbs: totalCarbs, mealID: meal.id) == nil
            if needsDose, advice.total > 0, !advice.isWithheld {
                let digits = store.settings.bolusDigits
                var reason = "Repas saisi à \(date.hourMinuteText) : \(advice.carbs.fr()) g, dose calculée \(advice.total.fr(digits)) U."
                if bolus > 0 { reason += " Attention : \(bolus.fr(digits)) U déjà notés avec ce repas." }
                loop?.proposeMealBolus(units: advice.total, reason: reason)
            }
        }
        if let pendingDraftID { store.releaseDraft(pendingDraftID) }
        savedMoment = moment
        reset()
        // Enregistrement réussi : seulement maintenant le brouillon sur disque est vidé.
        MealDraftStore.markSaved()
        refreshInsulinOnBoard()
        showingSaved = true
    }
}
