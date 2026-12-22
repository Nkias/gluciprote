// Rappel de la suite du repas (sorti de MealView.swift).
import SwiftUI
import UserNotifications

/// « Ne rien couper, d'autres plats arrivent » : rappel 30 min plus tard pour saisir la suite du repas.
enum MealFollowUpReminder {
    static let identifier = "glucoprot.mealFollowUp"

    static func schedule(after delay: TimeInterval = 30 * 60) {
        let content = UNMutableNotificationContent()
        content.title = "Suite du repas"
        content.body = "Saisis la suite de ton repas dans Gluciprote : la dose sera recalculée avec ce que Loop a déjà envoyé."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }
}
