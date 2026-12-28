import Foundation

/// Calcul local des heures. Un report ne peut pas changer de jour ni réactiver une alerte périmée.
enum MealReminderPolicy {
    static let delays = [15, 30, 45, 60]
    static let advance: TimeInterval = 30 * 60
    static let followUp: TimeInterval = 8 * 60

    static func minutes(_ date: Date, calendar: Calendar = .current) -> Int {
        calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }

    static func target(_ minutes: Int, after meal: Date, now: Date, calendar: Calendar = .current) -> Date? {
        guard (0..<1440).contains(minutes),
              let target = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0,
                                         of: meal, matchingPolicy: .strict),
              calendar.isDate(target, inSameDayAs: meal), target > meal, target > now else { return nil }
        return target
    }

    static func options(meal: Date, now: Date, calendar: Calendar = .current) -> [(delay: Int, time: Date)] {
        let start = minutes(meal, calendar: calendar)
        return delays.compactMap { delay in
            guard let date = target(start + delay, after: meal, now: now, calendar: calendar) else { return nil }
            return (delay, date)
        }
    }

    static func valid(_ meal: Date, current: Date?, now: Date, calendar: Calendar = .current) -> Bool {
        guard current == meal, calendar.isDate(meal, inSameDayAs: now) else { return false }
        return now >= meal.addingTimeInterval(-advance) && now < meal.addingTimeInterval(45 * 60)
    }

    /// Une relance ne doit jamais être programmée seule si la demande initiale échoue.
    static func dates(meal: Date, now: Date, deferred: Bool) -> [Date] {
        let first = meal.addingTimeInterval(-advance)
        if first > now { return [first, first.addingTimeInterval(followUp)] }
        guard deferred, meal.timeIntervalSince(now) > 60 else { return [] }
        return [meal.addingTimeInterval(-min(5 * 60, meal.timeIntervalSince(now) / 2))]
    }

    static func key(_ dayKey: String, meal: Date) -> String {
        dayKey + "." + String(Int(meal.timeIntervalSince1970))
    }

    /// Ce que les réglages de notification de l'iPhone permettent.
    struct Display: Equatable {
        var authorized: Bool
        /// Les notifications s'affichent sur l'écran verrouillé.
        var lockScreen: Bool
    }

    /// Après un report (V106, lot K : règle sortie de `verifyReport` pour être essayée, sans changement) :
    /// l'avertissement à donner quand un rappel attendu n'est pas confirmé, nil quand tout est en place.
    /// L'affichage sur l'écran verrouillé passe en premier : sans lui, aucun rappel n'est tenu pour confirmé.
    /// - Parameters:
    ///   - key: clé du repas reporté ; un rappel d'un autre repas ne confirme rien.
    ///   - first: identifiant du rappel anticipé (la relance porte le même, suivi de « .again »).
    ///   - fallback: identifiant du rappel à l'heure du repas.
    static func reportWarning(target: Date, now: Date, display: Display, key: String, first: String,
                              fallback: String, pending: [PendingReminder]) -> String? {
        func matches(_ id: String, _ date: Date? = nil) -> Bool {
            pending.contains { reminder in
                guard reminder.identifier == id, reminder.noticeKey == key,
                      let next = reminder.next, next > now, next <= target else { return false }
                if let date { return abs(date.timeIntervalSince(next)) < 1 }
                return next < target
            }
        }
        let advance = target.addingTimeInterval(-self.advance)
        if !display.authorized || !display.lockScreen {
            return "Affichage sur écran verrouillé non confirmé. Vérifie les réglages de notification."
        } else if target <= now {
            return "L’heure prévue est déjà atteinte. Vérifie le calendrier."
        } else if !matches(fallback, target) {
            return "Rappel à l’heure du repas non confirmé."
        } else if advance > now && !matches(first, advance) {
            return "Rappel anticipé non confirmé."
        } else if advance > now && !matches(first + ".again", advance.addingTimeInterval(followUp)) {
            return "Relance après huit minutes non confirmée."
        } else if advance <= now && target.timeIntervalSince(now) > 60 && !matches(first) {
            return "Rappel rapproché non confirmé."
        }
        return nil
    }
}

/// Une notification en attente, réduite à ce que la vérification d'un report regarde.
struct PendingReminder: Equatable {
    var identifier: String
    /// Clé du repas portée par la notification.
    var noticeKey: String?
    /// Prochaine date de déclenchement ; nil si la notification n'a pas de déclencheur daté.
    var next: Date?
}

/// Les tentatives et les gestes ne sont jamais interprétés comme une délivrance ou une lecture.
@MainActor
enum MealNoticeLedger {
    private static let key = "gluciprote.v105.mealNotices"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: Store.appGroup) }
    static func has(_ id: String) -> Bool { entries[id] != nil }
    static func answer(_ id: String) {
        let now = Date().timeIntervalSince1970
        var next = entries.filter { now - $0.value < 3 * 86400 }
        next[id] = now
        defaults?.set(next, forKey: key)
    }
    private static var entries: [String: Double] {
        defaults?.dictionary(forKey: key) as? [String: Double] ?? [:]
    }
}
