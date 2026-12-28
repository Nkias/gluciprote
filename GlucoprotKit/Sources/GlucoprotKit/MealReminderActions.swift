import Foundation
import UIKit
import SwiftUI
import UserNotifications
import OSLog

extension Glucoprot {
    static let mealActionsID = preBolusPrefix + ".planning"
    static let reminderPrefix = preBolusPrefix + ".anticipation."
    static let reminderLog = Logger(subsystem: "Gluciprote", category: "RappelsRepas")
    enum MealAction: String { case stop = "repas.stop", eat = "repas.maintenant", later = "repas.report", skip = "repas.absent" }

    func registerMealActions() async {
        let center = UNUserNotificationCenter.current()
        var categories = await center.notificationCategories()
        let buttons: [(MealAction,String)] = [(.stop,"Stop"), (.eat,"Je mange maintenant"),
                                              (.later,"Je mange plus tard"), (.skip,"Je ne mange pas")]
        let actions = buttons.map { item in
            UNNotificationAction(identifier: item.0.rawValue, title: item.1,
                                 options: item.0 == .stop || item.0 == .skip
                                   ? [.authenticationRequired, .destructive] : [.authenticationRequired, .foreground])
        }
        let category = UNNotificationCategory(identifier: Self.mealActionsID, actions: actions, intentIdentifiers: [])
        if categories.first(where: { $0.identifier == Self.mealActionsID })?.actions.map(\.identifier) == actions.map(\.identifier) { return }
        categories = categories.filter { $0.identifier != Self.mealActionsID }
        categories.insert(category)
        center.setNotificationCategories(categories)
    }

    var reminderBridge: MealReminderBridge? { bridge as? MealReminderBridge }

    func selectedHabits(day: Date, source: [PreBolusHabit]) -> [PreBolusHabit] {
        let adjusted = PreBolusPlanner.adjusted(source, day: day, settings: store.settings, meals: store.meals)
        return adjusted.compactMap { habit in
            switch reminderBridge?.reminderChange(habit.moment, day: day) {
            case .skip: return nil
            case .deferTo(let minutes):
                guard (0..<1440).contains(minutes) else { return nil }
                return PreBolusHabit(moment: habit.moment, minutes: minutes, estimatedCarbs: habit.estimatedCarbs)
            default: return habit
            }
        }
    }

    static func reminderKey(_ moment: MealMoment, _ time: Date) -> String {
        MealReminderPolicy.key(PreBolusLog.key(for: moment, on: time), meal: time)
    }

    func attachMealActions(_ content: UNMutableNotificationContent, moment: MealMoment, meal: Date) {
        content.categoryIdentifier = Self.mealActionsID
        content.userInfo["mealDate"] = meal.timeIntervalSince1970
        content.userInfo["moment"] = moment.rawValue
        content.userInfo["noticeKey"] = Self.reminderKey(moment, meal)
    }

    private func reminderIsCurrent(_ moment: MealMoment, _ meal: Date) -> Bool {
        let now = Date()
        guard !MealNoticeLedger.has("stop." + Self.reminderKey(moment, meal)), store.settings.tracksGlucose, store.settings.preBolusMoments.contains(moment), bridge.userGivesMealBoluses,
              !PreBolusPlanner.isDone(moment, mealTime: meal, meals: store.meals, now: now),
              let habit = selectedHabits(day: now, source: bridge.preBolusHabits(now: now)).first(where: { $0.mealMoment == moment })
        else { return false }
        let date = PreBolusPlanner.mealTime(on: now, minutes: habit.minutes)
        return MealReminderPolicy.valid(meal, current: date, now: now)
    }

    func handleMealAction(_ response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let raw = info["moment"] as? String, let moment = MealMoment(rawValue: raw),
              let stamp = info["mealDate"] as? Double, stamp.isFinite, abs(stamp - Date().timeIntervalSince1970) < 86400
        else { return }
        let meal = Date(timeIntervalSince1970: stamp)
        let key = Self.reminderKey(moment, meal)
        guard info["noticeKey"] as? String == key, reminderIsCurrent(moment, meal) else {
            await mealStatus("Ce rappel n’est plus actuel. Vérifie le repas dans Loop.")
            return
        }
        guard let action = MealAction(rawValue: response.actionIdentifier) else {
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                navigation.tab = .meal
            }
            return
        }
        switch action {
        case .eat:
            acknowledgeMeal(moment, meal)
            await refreshMealNotifications()
            navigation.tab = .meal
        case .later:
            await showReminderPicker(moment, meal)
        case .skip, .stop:
            await applyMealAction(action, moment: moment, meal: meal, target: nil)
        }
    }

    func acknowledgeMeal(_ moment: MealMoment, _ meal: Date) {
        let key = Self.reminderKey(moment, meal)
        MealNoticeLedger.answer(key)
        let slot = PreBolusLog.key(for: moment, on: meal)
        let ids = [Self.reminderPrefix + key, Self.reminderPrefix + key + ".again",
                   Self.preBolusFallbackPrefix + "." + slot]
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids + [Self.preBolusPrefix + "." + slot])
        PreBolusPrompt.dismiss(PreBolusLog.key(for: moment, on: meal))
    }

    private func showReminderPicker(_ moment: MealMoment, _ meal: Date) async {
        for _ in 0..<20 {
            if let scene = UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene}).first(where: { $0.activationState == .foregroundActive }),
               var top = scene.windows.first(where: \.isKeyWindow)?.rootViewController {
                while let next = top.presentedViewController { top = next }
                if top.viewIfLoaded?.window != nil && !top.isBeingDismissed && !top.isBeingPresented && !(top is UIAlertController) {
                    let view = MealReminderView(title: moment.label, meal: meal) { [weak self] date in
                        Task { @MainActor in
                            await self?.applyMealAction(.later, moment: moment, meal: meal, target: date)
                        }
                    }
                    top.present(UIHostingController(rootView: view), animated: true)
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        await mealStatus("Impossible d’ouvrir le choix de l’heure. Utilise le graphique des repas. Aucun report enregistré.")
    }

    private func applyMealAction(_ action: MealAction, moment: MealMoment, meal: Date, target: Date?) async {
        store.reloadIfChanged()
        guard let kind = PreBolusHabit.Moment(rawValue: moment.rawValue), let calendarBridge = reminderBridge,
              reminderIsCurrent(moment, meal) else {
            await mealStatus("Horaire modifié ou repas déjà saisi. Aucune modification effectuée.")
            return
        }
        let change: MealChangeRequest
        let text: String
        switch action {
        case .later:
            guard let target, MealReminderPolicy.target(MealReminderPolicy.minutes(target), after: meal, now: Date()) == target else {
                await mealStatus("Heure dépassée ou invalide. Aucun report enregistré.")
                return
            }
            change = .deferTo(minutes: MealReminderPolicy.minutes(target))
            text = "Repas reporté à " + target.hourMinuteText + "."
        case .skip: change = .skip; text = "Repas retiré du calendrier du jour."
        case .stop:
            MealNoticeLedger.answer("stop." + Self.reminderKey(moment, meal))
            acknowledgeMeal(moment, meal)
            let result = await calendarBridge.stopHabitualReminder(kind, at: meal)
            await refreshMealNotifications()
            await mealStatus(result + " Rappels arrêtés. Le calendrier reste inchangé. Vérifie la pompe pour un bolus en cours.")
            return
        case .eat: return
        }
        bridge.changeMeal(kind, on: meal, to: change)
        guard calendarBridge.reminderChange(kind, day: meal) == change else {
            await mealStatus("Modification non confirmée. Vérifie le calendrier et le suivi du repas.")
            return
        }
        acknowledgeMeal(moment, meal)
        let status = await calendarBridge.stopHabitualReminder(kind, at: meal)
        await refreshMealNotifications()
        let message = text + " " + status + " Vérifie la pompe pour toute administration en cours."
        if action == .later, let target {
            await verifyReport(moment, target: target, status: message)
        } else {
            await mealStatus(message)
        }
    }

    private func verifyReport(_ moment: MealMoment, target: Date, status: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let requests = await center.pendingNotificationRequests()
        let now = Date()
        let key = Self.reminderKey(moment, target)
        let first = Self.reminderPrefix + key
        let fallback = Self.preBolusFallbackPrefix + "." + PreBolusLog.key(for: moment, on: target)
        guard let kind = PreBolusHabit.Moment(rawValue: moment.rawValue),
              reminderBridge?.reminderChange(kind, day: target) == .deferTo(minutes: MealReminderPolicy.minutes(target)),
              !MealNoticeLedger.has(key), !MealNoticeLedger.has("stop." + key) else { return }
        // V106, lot K : la décision est la règle pure `MealReminderPolicy.reportWarning`, essayée à part.
        let pending = requests.map { request in
            PendingReminder(identifier: request.identifier,
                            noticeKey: request.content.userInfo["noticeKey"] as? String,
                            next: (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate())
        }
        let display = MealReminderPolicy.Display(authorized: settings.authorizationStatus == .authorized,
                                                 lockScreen: settings.lockScreenSetting == .enabled)
        let warning = MealReminderPolicy.reportWarning(target: target, now: now, display: display, key: key,
                                                       first: first, fallback: fallback, pending: pending)
        guard let warning else {
            await mealStatus(status)
            return
        }
        let message = warning + " " + status
        if await showReportWarning(message) { return }
        await mealStatus(message)
    }

    func mealStatus(_ text: String) async {
        let content = UNMutableNotificationContent()
        content.title = "Suivi du repas"
        content.body = text
        content.sound = .default
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.preBolusPrefix + ".status." + UUID().uuidString, content: content, trigger: nil))
        } catch { Self.reminderLog.error("Impossible de publier le résultat du changement d’horaire.") }
    }

    private func showReportWarning(_ message: String) async -> Bool {
        for _ in 0..<12 {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene})
                .first(where: { $0.activationState == .foregroundActive }) else { return false }
            if var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController {
                while let next = top.presentedViewController { top = next }
                if top.viewIfLoaded?.window != nil && !top.isBeingPresented && !top.isBeingDismissed &&
                    !(top is UIAlertController) && !(top is UIHostingController<MealReminderView>) {
                    let alert = UIAlertController(title: "Rappels à vérifier", message: message, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "Fermer", style: .default))
                    top.present(alert, animated: true)
                    return true
                }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }
}
