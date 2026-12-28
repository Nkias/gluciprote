import Foundation
import UIKit
import UserNotifications

/// Alerte « c'est l'heure du bolus » dans Loop (tant que l'utilisateur fait lui-même ses bolus de repas) : vérification à chaque passage, notification,
/// et bouton « J'ai injecté » qui enregistre le repas préparé et sa dose d'un geste (iPhone déverrouillé).
extension Glucoprot {
    public static let preBolusPrefix = "gluciprote.prebolus"
    private static let recordAction = "gluciprote.prebolus.record"

    private enum Key {
        static let draftID = "draftID", units = "units", carbs = "carbs", moment = "moment", alertDate = "alertDate"
    }

    func checkPreBolus(now: Date = .now) async {
        let settings = store.settings
        guard settings.tracksGlucose, bridge.userGivesMealBoluses, !settings.preBolusMoments.isEmpty else { return }
        // Heure visée : réglée à la main, sinon celle d'un repas « tôt » (semaine et week-end séparés).
        let habits = selectedHabits(day: now, source: bridge.preBolusHabits(now: now))
            .filter { settings.preBolusMoments.contains($0.mealMoment) }
        guard !habits.isEmpty else { return }
        let iob = await ActiveInsulin.current(store: store, loop: bridge)
        let reading = BolusPreview.freshReading(store: store.glucoseReadings, libre: libre.current?.reading, now: now)
        let forecast = GlucoseForecast.make(readings: store.glucoseReadings, meals: store.insulinMeals, settings: settings)
        let drafts = store.todayDrafts(now: now).filter { !$0.entries.isEmpty }
        await registerMealActions()
        for habit in habits {
            let slot = PreBolusLog.key(for: habit.mealMoment, on: now)
            let date = PreBolusPlanner.mealTime(on: now, minutes: habit.minutes)
            let key = Self.reminderKey(habit.mealMoment, date)
            guard !MealNoticeLedger.has("processed." + slot), !MealNoticeLedger.has("stop." + key),
                  selectedHabits(day: now, source: bridge.preBolusHabits(now: now)).contains(habit) else { continue }
            let draft = drafts.first { $0.moment == habit.mealMoment }
                .map { PreBolusPlanner.Draft(id: $0.id, carbs: store.carbs(of: $0.entries)) }
            guard let alert = PreBolusPlanner.evaluate(
                habit: habit, now: now, settings: settings, reading: reading, trend: forecast?.trend,
                unexplained: forecast?.unexplainedTrend ?? 0, meals: store.insulinMeals, insulinOnBoard: iob, draft: draft,
                alreadySent: PreBolusLog.wasSent(habit.mealMoment, on: now)) else { continue }
            // Une erreur iOS ne doit ni répéter un appel au connecteur, ni supprimer le secours.
            MealNoticeLedger.answer("processed." + slot)
            if await post(alert, now: now) {
                PreBolusLog.markSent(habit.mealMoment, on: now)
                UNUserNotificationCenter.current().removePendingNotificationRequests(
                    withIdentifiers: [Self.preBolusFallbackPrefix + "." + slot])
            }
        }
    }

    static let preBolusFallbackPrefix = "\(preBolusPrefix).fallback"

    /// Filets de sécurité des 7 prochains jours, programmés dans l'iPhone (délivrés même si Loop dort), à l'heure
    /// visée de chaque repas. Reprogrammés à chaque passage.
    func refreshMealNotifications() async {
        if refreshingMealAlerts { repeatMealRefresh = true; return }
        refreshingMealAlerts = true
        defer { refreshingMealAlerts = false }
        repeat {
            repeatMealRefresh = false
            await schedulePreBolusFallbacks()
        } while repeatMealRefresh
    }

    func schedulePreBolusFallbacks(now: Date = .now) async {
        let center = UNUserNotificationCenter.current()
        await registerMealActions()
        let old = await center.pendingNotificationRequests()
        let pending = Set(old.map(\.identifier).filter {
            $0.hasPrefix(Self.preBolusFallbackPrefix + ".") || $0.hasPrefix(Self.reminderPrefix)
        })
        var keep = Set<String>()
        var prompts: [PreBolusPrompt] = []
        defer {
            if !repeatMealRefresh {
                center.removePendingNotificationRequests(withIdentifiers: Array(pending.subtracting(keep)))
                PreBolusPrompt.replaceUpcoming(with: prompts, now: now)
            }
        }
        let settings = store.settings
        guard settings.tracksGlucose, bridge.userGivesMealBoluses, !settings.preBolusMoments.isEmpty else { return }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        for offset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let source = bridge.preBolusHabits(now: day.addingTimeInterval(12 * 3600))
            for habit in selectedHabits(day: day, source: source) {
                if repeatMealRefresh { return }
                let moment = habit.mealMoment
                let meal = PreBolusPlanner.mealTime(on: day, minutes: habit.minutes)
                let key = Self.reminderKey(moment, meal)
                let slot = PreBolusLog.key(for: moment, on: meal)
                guard meal > now, calendar.component(.hour, from: meal) >= 6,
                      settings.preBolusMoments.contains(moment), !MealNoticeLedger.has("stop." + key),
                      !PreBolusPlanner.isDone(moment, mealTime: meal, meals: store.meals, now: now) else { continue }
                let deferred: Bool
                if case .deferTo = reminderBridge?.reminderChange(habit.moment, day: meal) { deferred = true }
                else { deferred = false }
                let fallback = Self.preBolusFallbackPrefix + "." + slot
                if (!PreBolusLog.wasSent(moment, on: meal) || deferred) && !MealNoticeLedger.has(key) {
                    let content = UNMutableNotificationContent()
                    content.title = moment.label + " à " + meal.hourMinuteText
                    content.body = "Vérifie le suivi du repas et les envois déjà effectués dans Loop."
                    content.sound = .default
                    attachMealActions(content, moment: moment, meal: meal)
                    keep.insert(fallback)
                    prompts.append(PreBolusPrompt(key: slot, moment: moment, title: content.title,
                                                  body: content.body, date: meal, isFallback: true))
                    let existing = old.first(where: { $0.identifier == fallback })
                    if existing?.content.userInfo["noticeKey"] as? String != key {
                        // L’identifiant stable permet à iOS de remplacer le rappel sans trou entre retrait et ajout.
                        let ok = await addMealNotice(content, id: fallback, date: meal)
                        if !ok, let existing, let prior = existing.content.userInfo["noticeKey"] as? String, prior != key {
                            center.removePendingNotificationRequests(withIdentifiers: [fallback])
                            await mealStatus("Nouvel horaire enregistré, mais rappel indisponible. Vérifie le calendrier.")
                        }
                    }
                }
                // Une seule journée d’anticipations pour ne pas saturer la file de notifications.
                guard meal.timeIntervalSince(now) <= 86400, !MealNoticeLedger.has(key),
                      !store.todayDrafts(now: day).contains(where: { $0.moment == moment && !$0.entries.isEmpty }) else { continue }
                let first = Self.reminderPrefix + key
                let again = first + ".again"
                if pending.contains(first) { keep.insert(first) }
                if pending.contains(again) { keep.insert(again) }
                let dates = MealReminderPolicy.dates(meal: meal, now: now, deferred: deferred)
                let paired = "paired." + key
                if !dates.isEmpty && !pending.contains(first) && (!MealNoticeLedger.has("scheduled." + key) || dates.count == 2) {
                    let content = UNMutableNotificationContent()
                    content.title = moment.label + " prévu à " + meal.hourMinuteText
                    content.body = "Confirme le moment du repas ou choisis une autre heure. Vérifie le suivi dans Loop."
                    content.sound = .default
                    attachMealActions(content, moment: moment, meal: meal)
                    guard await addMealNotice(content, id: first, date: dates[0]) else { continue }
                    MealNoticeLedger.answer("scheduled." + key)
                    if dates.count == 2 { MealNoticeLedger.answer(paired) }
                    keep.insert(first)
                }
                let retry = meal.addingTimeInterval(-MealReminderPolicy.advance + MealReminderPolicy.followUp)
                if retry > now, MealNoticeLedger.has(paired), !MealNoticeLedger.has(key), !pending.contains(again) {
                    let content = UNMutableNotificationContent()
                    content.title = "Rappel du repas de " + meal.hourMinuteText
                    content.body = "Vérifie le suivi dans Loop. Si l’heure a changé, indique le nouvel horaire."
                    content.sound = .default
                    attachMealActions(content, moment: moment, meal: meal)
                    if await addMealNotice(content, id: again, date: retry) {
                        if MealNoticeLedger.has(key) { center.removePendingNotificationRequests(withIdentifiers: [again]) }
                        else { keep.insert(again) }
                    }
                }
            }
        }
    }

    private func addMealNotice(_ content: UNMutableNotificationContent, id: String, date: Date) async -> Bool {
        guard date > Date() else { return false }
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content,
                              trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
            return true
        } catch {
            Self.reminderLog.error("Échec de programmation d’un rappel de repas.")
            return false
        }
    }

    private func post(_ alert: PreBolusAlert, now: Date) async -> Bool {
        let settings = store.settings
        let content = UNMutableNotificationContent()
        let time = alert.mealTime.hourMinuteText
        let moment = alert.moment
        content.sound = .default
        content.userInfo = [Key.moment: moment.rawValue, Key.alertDate: now.timeIntervalSince1970]
        var category = "\(Self.preBolusPrefix).open"
        switch alert.kind {
        case let .reminder(glucose, carbs, units):
            content.title = "\(moment.emoji) \(moment.label) vers \(time)"
            let scale = pow(10, Double(settings.bolusDigits))
            let dose = ((units * scale).rounded(.down) / scale).fr(settings.bolusDigits)
            content.body = units > 0 && carbs > 0
                ? "C'est l'heure du bolus : ≈ \(dose) U pour \(carbs.fr()) g, ton \(moment.label.lowercased()) habituel (glycémie \(settings.formatGlucose(glucose)) à \(now.hourMinuteText)). Ajuste dans Repas selon ce que tu manges."
                : "C'est l'heure du bolus (glycémie \(settings.formatGlucose(glucose))). Saisis ton repas dans Gluciprote."
            // Le rappel ne doit appeler aucun des deux chemins de départ sous Loop ou Trio.
            if bridge.pumpPilotAlgorithmID != "sur-mesure" {
                content.body = "Rappel du repas habituel. Aucun bolus n’est lancé par ce rappel. Vérifie ton repas et valide toi-même ton bolus."
            } else if units > 0 && carbs > 0 {
                let reason = "\(moment.label) habituel vers \(time) : dose estimée pour \(carbs.fr()) g. Saisis le repas pour ajuster."
                if bridge.automaticMealDosing {
                    bridge.startAutomaticMeal(units: units, carbs: carbs, moment: moment.rawValue, mealTime: alert.mealTime,
                                              reason: reason, basis: alert.basis)
                    content.body = "Repas habituel détecté à cette heure. Vérifie le suivi du repas pour connaître les envois confirmés."
                } else {
                    bridge.proposeHabitualReminder(units: units, reason: reason, mealTime: alert.mealTime, basis: alert.basis)
                }
            }
        case let .noRecentGlucose(draftID):
            content.title = "\(moment.emoji) \(moment.label) vers \(time)"
            content.body = "C'est bientôt l'heure du bolus. Pas de glycémie récente : vérifie-la avant le bolus."
            if let draftID { content.userInfo[Key.draftID] = draftID.uuidString }
        case let .low(glucose):
            content.title = "\(moment.emoji) \(moment.label) vers \(time) : glycémie basse"
            content.body = "Glycémie \(settings.formatGlucose(glucose)) : resucre-toi, pas de bolus pour l'instant."
        case let .prepared(draftID, carbs, rawUnits, glucose, readingDate):
            // La dose affichée est exactement celle enregistrée par le bouton (même arrondi).
            let scale = pow(10, Double(settings.bolusDigits))
            let units = (rawUnits * scale).rounded(.down) / scale
            let dose = units.fr(settings.bolusDigits)
            content.title = "\(moment.emoji) \(moment.label) préparé · \(carbs.fr()) g"
            content.userInfo[Key.draftID] = draftID.uuidString
            // Le brouillon ne vaut pas validation. Seule la personne peut ouvrir puis confirmer le repas.
            if units > 0 && bridge.recordsDosesOnly {
                content.body = "C'est l'heure du bolus : ≈ \(dose) U (glycémie \(settings.formatGlucose(glucose)) à \(readingDate.hourMinuteText)). Mange vers \(time). Après l'injection, « J'ai injecté \(dose) U » enregistre tout (iPhone déverrouillé)."
                content.userInfo[Key.units] = units
                content.userInfo[Key.carbs] = carbs
                category = await registerRecordCategory(units: units, digits: settings.bolusDigits)
            } else {
                content.body = "C'est l'heure du bolus : ≈ \(dose) U (glycémie \(settings.formatGlucose(glucose)) à \(readingDate.hourMinuteText)). Mange vers \(time). Touche pour ouvrir le repas."
            }
        }
        content.categoryIdentifier = category
        if case .reminder = alert.kind {
            attachMealActions(content, moment: moment, meal: alert.mealTime)
        }
        // Grand message à l'écran, en plus de la notification (`PreBolusPrompt`).
        PreBolusPrompt.save(PreBolusPrompt(key: PreBolusLog.key(for: moment, on: now), moment: moment,
                                           title: content.title, body: content.body, date: now), now: now)
        let identifier = "\(Self.preBolusPrefix).\(PreBolusLog.key(for: moment, on: now))"
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            return true
        } catch {
            Self.reminderLog.error("Alerte non enregistrée par iOS. Le rappel de secours reste disponible.")
            return false
        }
    }

    /// Le titre d'un bouton de notification est fixé par sa catégorie : une catégorie par dose, les autres
    /// catégories de Loop gardées.
    private func registerRecordCategory(units: Double, digits: Int) async -> String {
        let center = UNUserNotificationCenter.current()
        let identifier = "\(Self.preBolusPrefix).record.\(units.fr(digits))"
        let action = UNNotificationAction(identifier: Self.recordAction, title: "J'ai injecté \(units.fr(digits)) U",
                                          options: [.authenticationRequired])
        let category = UNNotificationCategory(identifier: identifier, actions: [action], intentIdentifiers: [])
        var categories = await center.notificationCategories()
        categories = categories.filter { !$0.identifier.hasPrefix("\(Self.preBolusPrefix).record.") }
        categories.insert(category)
        center.setNotificationCategories(categories)
        return identifier
    }

    /// Réponse à une alerte avant le repas ; false si la notification n'est pas la nôtre.
    public func handlePreBolus(_ response: UNNotificationResponse) async -> Bool {
        let content = response.notification.request.content
        guard content.categoryIdentifier.hasPrefix(Self.preBolusPrefix) else { return false }
        store.reloadIfChanged()
        if content.categoryIdentifier == Self.mealActionsID {
            await handleMealAction(response)
            return true
        }
        let info = content.userInfo
        let draftID = (info[Key.draftID] as? String).flatMap(UUID.init(uuidString:))
        if response.actionIdentifier == Self.recordAction {
            guard let draftID, let units = info[Key.units] as? Double, let carbs = info[Key.carbs] as? Double,
                  let moment = (info[Key.moment] as? String).flatMap(MealMoment.init(rawValue:)),
                  let alertTime = info[Key.alertDate] as? Double else {
                await notifyNotRecorded("Ouvre Gluciprote pour enregistrer ton repas et ta dose.")
                return true
            }
            // iOS peut suspendre Loop en arrière-plan : on demande le temps de finir l'enregistrement.
            let task = UIApplication.shared.beginBackgroundTask(withName: "Gluciprote J'ai injecté")
            await recordPreparedMeal(draftID: draftID, units: units, carbs: carbs, moment: moment,
                                     alertDate: Date(timeIntervalSince1970: alertTime))
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
            return true
        }
        // Toucher la notification : le repas préparé s'ouvre dans l'écran Repas (bolus recalculé), sinon l'écran Repas.
        if let draftID, store.isLiveDraft(draftID), let draft = store.drafts.first(where: { $0.id == draftID }) {
            navigation.sendToMeal(store.pendingMeal(for: draft))
        } else {
            navigation.tab = .meal
        }
        return true
    }

    /// Même enregistrement que l'écran Repas au stylo : glucides notés dans Loop (jamais la dose, qui n'y entre que par la pompe), repas gardé, brouillon effacé.
    /// La dose est celle de la notification, celle que l'utilisateur a injectée : jamais recalculée.
    private func recordPreparedMeal(draftID: UUID, units: Double, carbs alertCarbs: Double, moment: MealMoment,
                                    alertDate: Date) async {
        let now = Date.now
        let refusal = PreBolusRecording.refusal(
            draftIsLive: store.isLiveDraft(draftID), moment: moment, alertDate: alertDate, units: units,
            meals: store.meals, recordsByHand: bridge.userGivesMealBoluses && bridge.recordsDosesOnly, now: now)
        guard refusal == nil, let draft = store.drafts.first(where: { $0.id == draftID }) else {
            await notifyNotRecorded(refusal == .mealAlreadyRecorded
                ? "Un repas a déjà été enregistré pour ce moment : rien n'a été ajouté."
                : "Ouvre Gluciprote pour enregistrer ton repas et ta dose.")
            return
        }
        let lines = store.resolve(draft.entries)
        let items = lines.map { $0.food.item(quantity: $0.entry.quantity, mode: $0.entry.mode) }
        let carbs = items.reduce(0) { $0 + $1.carbs }
        // Repas modifié depuis l'alerte : la dose affichée ne correspond plus, rien n'est enregistré.
        guard abs(carbs - alertCarbs) < 0.5 else {
            await notifyNotRecorded("Le repas préparé a changé depuis l'alerte : ouvre Gluciprote pour l'enregistrer.")
            return
        }
        // Réservé : l'écran Repas ne peut plus l'enregistrer en même temps (et inversement).
        guard store.claimDraft(draftID) else {
            await notifyNotRecorded("Ce repas est déjà en cours d'enregistrement dans Gluciprote.")
            return
        }
        defer { store.releaseDraft(draftID) }
        let iob = await ActiveInsulin.current(store: store, loop: bridge)
        let carbsOnBoard = GlucoseModel.carbsOnBoard(meals: store.insulinMeals, at: now)
        let added = await bridge.addCarbs(carbs, date: now, foodType: draft.moment.emoji)
        guard added.saved else {
            await notifyNotRecorded("Loop n'a pas pu noter les glucides : ouvre Gluciprote pour enregistrer ton repas.")
            return
        }
        // Glucides partis dans Loop : le brouillon est consommé tout de suite, même si l'app est suspendue
        // avant la fin (jamais revalidé, donc jamais de glucides en double).
        DraftDeletions.markDeleted([draftID])
        // Seuls les glucides partent dans Loop : la dose n'y entre que par la pompe (son journal fait foi).
        let reading = BolusPreview.freshReading(store: store.glucoseReadings, libre: libre.current?.reading, now: now)
        let meal = Meal(date: now, items: items, glucose: reading.map { BolusPreview.roundedGlucose($0, unit: store.settings.glucoseUnit) },
                        bolus: units, moment: draft.moment, byPen: bridge.isPumpConfigured ? true : nil)
        store.commitMeal(meal, inLoop: true, loopCarbEntry: added.carbEntryID, manualDose: nil, injectedByPump: true,
                         forecastContext: .init(insulinOnBoard: iob, carbsOnBoard: carbsOnBoard, advisedBolus: units, resugar: false),
                         delay: 0, monitor: monitor,
                         quantities: lines.map { (foodID: $0.food.id, quantity: $0.entry.quantity, mode: $0.entry.mode) },
                         draftID: draftID)
    }

    /// Loop relancé par « J'ai injecté » sans que Gluciprote ait pu démarrer : rien n'a été enregistré.
    public static func notifyPreBolusUnavailable() {
        let content = UNMutableNotificationContent()
        content.title = "Repas non enregistré"
        content.body = "Loop n'était pas prêt : ouvre Gluciprote pour enregistrer ton repas et ta dose."
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "\(preBolusPrefix).failed.\(UUID().uuidString)", content: content, trigger: nil))
    }

    private func notifyNotRecorded(_ body: String, title: String = "Repas non enregistré") async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "\(Self.preBolusPrefix).failed.\(UUID().uuidString)", content: content, trigger: nil))
    }
}
