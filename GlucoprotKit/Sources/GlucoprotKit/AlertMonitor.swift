import BackgroundTasks
import Foundation
import Observation
import UIKit
import UserNotifications

/// Surveille la prévision : au premier plan à chaque mesure, et au contrôle prévu après chaque repas (Z).
/// Dans Loop, aucune tâche de fond n'est enregistrée : app fermée, rien n'est vérifié (V104). Seule l'app
/// autonome se fait réveiller par iOS, environ toutes les 2 h.
/// Une alerte nouvelle envoie une notification (son et vibration) et affiche un bandeau dans l'app ; le toucher ouvre le détail.
/// Tout est calculé sans IA ; Claude n'est appelé que sur demande, depuis le détail.
@MainActor
@Observable
final class AlertMonitor {
    static let taskIdentifier = "fr.webup.glucoprot.analyse"
    /// Une même alerte n'est pas renvoyée avant ce délai.
    static let repeatDelay: TimeInterval = 60 * 60
    static let backgroundInterval: TimeInterval = 2 * 60 * 60

    /// Phrase de la page des alertes sur l'app fermée (V104).
    nonisolated static func closedAppNote(standalone: Bool) -> String {
        standalone
            ? "App fermée : iOS réveille Gluciprote environ toutes les 2 h, plus rarement si la batterie est faible ou si l'app n'a pas servi depuis longtemps."
            : "App fermée : la prévision n'est plus vérifiée. Rouvre Loop."
    }

    private(set) var active: [ForecastAlert] = []
    /// Alertes ponctuelles (contrôle après un repas), gardées jusqu'à ce qu'on les masque.
    private var pinned: [ForecastAlert] = []
    /// Alerte ouverte en détail.
    var presented: ForecastAlert?
    /// Change à chaque nouvelle alerte : déclenche la vibration du bandeau.
    private(set) var alertCount = 0
    private(set) var lastCheck: Date?

    private let defaults = UserDefaults.standard

    /// Recalcule la prévision. `syncSensor` relit d'abord LibreLinkUp (en arrière-plan surtout).
    func check(store: Store, libre: LibreService, syncSensor: Bool) async {
        // Données partagées avec Loop : relues si l'autre app les a modifiées.
        store.reloadIfChanged()
        let settings = store.settings
        // Alertes de santé : lues dans le cache seul (aucune requête à Santé ici), sur tous les chemins.
        let healthActive = settings.healthAlerts ? HealthAlerts.alerts(
            vitals: HealthVitals.shared.cache, present: HealthVitals.shared.present(settings: settings), now: .now) : []
        await notifyHealth(healthActive, settings: settings)
        // L'îlot dynamique a besoin de mesures fraîches même quand les alertes de prévision sont coupées.
        guard settings.tracksGlucose, settings.forecastAlerts || settings.islandEnabled else {
            active = healthActive
            return
        }
        if syncSensor { await libre.sync(into: store, force: true) }
        guard settings.forecastAlerts else {
            active = healthActive
            return
        }
        lastCheck = .now
        // Prévision réelle de Loop, notée pour la comparaison (Autre › Prévision) ; rien sans Loop.
        LoopForecastLog.record()
        // Bolus faits à part dans Loop comptés (04/12/2026) : sans eux, un pré-bolus de 15,5 U déclaré dans Loop était
        // ignoré et la prévision annonçait 369 mg/dL pour un dîner bien couvert.
        let meals = store.insulinMeals
        let now = Date.now
        let nextMeal = Glucoprot.shared?.bridge.expectedMeals(now: now)
            .filter { !$0.skipped && $0.start > now }.min { $0.start < $1.start }
        let forecast = GlucoseForecast.make(readings: store.glucoseReadings, meals: meals, settings: settings, now: now,
                                             nextExpectedMeal: nextMeal.map { (start: $0.start, label: $0.mealMoment.label) })
        // Repas récent : un vrai repas (une dose seule n'en est pas un), avec ses bolus faits à part.
        let recentMeal = meals
            .filter { $0.date <= .now && $0.date > Date.now.addingTimeInterval(-6 * 3600) && !$0.items.isEmpty && ($0.carbs >= 5 || $0.bolus > 0) }
            .max { $0.date < $1.date }
        let recentAnalysis = recentMeal.flatMap {
            MealAnalysis.make(for: $0, meals: meals, readings: store.glucoseReadings, settings: settings)
        }
        var alerts = (forecast?.alerts ?? []).map { alert in
            var alert = alert
            alert.mealID = recentMeal?.id
            alert.causes = alert.isLow
                ? ForecastAlert.lowCauses(meals: meals, readings: store.glucoseReadings, settings: settings)
                : ForecastAlert.highCauses(meal: recentMeal, analysis: recentAnalysis, trend: forecast?.trend, settings: settings)
            return alert
        }
        if var pump = ForecastAlert.pumpFailure(readings: store.glucoseReadings, meals: meals, settings: settings) {
            pump.mealID = recentMeal?.id
            // Plus grave qu'une hyper : elle passe devant.
            alerts.removeAll { $0.kind == .hyper || $0.kind == .fastRise }
            alerts.insert(pump, at: 0)
        }
        pinned += checkWatchedMeals(store: store, meals: meals)
        // Alerte après repas dépassée (glycémie revenue dans la plage, ou plus de 3 h) : retirée.
        pinned = pinned.filter { $0.isStillRelevant(readings: store.glucoseReadings, settings: settings, now: .now) }
        alerts += pinned.filter { pin in !alerts.contains { $0.kind == pin.kind } }
        // Alertes désactivées une par une dans la page Alertes (V103) ; sous 55 mg/dL, l'hypo passe toujours.
        let latest = store.glucoseReadings.last { $0.source.isSensor && $0.date > .now.addingTimeInterval(-20 * 60) }?.mgdl
        alerts = alerts.filter { AlertSwitchStore.allows($0.kind, latestMgdl: latest) }
        let fresh = alerts.filter(isNew)
        active = alerts + healthActive
        guard !fresh.isEmpty else { return }
        alertCount += 1
        var anySound = false
        let muted = LoopAlertsMute.isMuted()
        for alert in fresh {
            defaults.set(Date.now, forKey: key(alert))
            let silent = Self.isSilent(alert, settings: settings, readings: store.glucoseReadings, now: .now)
            // Coupure « Alertes » de Loop : la notification est déjà filtrée, la vibration aussi (05/12/2026).
            anySound = anySound || (!silent && !(muted && !LoopAlertsMute.keeps(alert.kind)) && !LoopAlertsMute.silencedByMode(alert.kind))
            await notify(alert, silent: silent)
        }
        // Vibration seulement si au moins une alerte sonne.
        if anySound { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    }

    /// Seuil (mg/dL) sous lequel une glycémie mesurée sonne toujours, même de nuit interrupteur coupé.
    /// (Voir aussi `LoopAlertsMute` : coupure choisie dans Loop.)
    nonisolated static let nightFloor = 55.0

    /// Choix de son par alerte (`AlertSoundStore`) et interrupteur « Son des alarmes d'hypo la nuit (0 h – 6 h) » : l'alerte
    /// reste toujours affichée, seul le son est coupé. Une glycémie mesurée sous 55 sonne toujours.
    /// Ne touche qu'aux alertes de prévision de Gluciprote, jamais à celles de Loop ni du capteur.
    nonisolated static func isSilent(_ alert: ForecastAlert, settings: Settings, readings: [GlucoseReading],
                                     now: Date, calendar: Calendar = .current,
                                     sounds: UserDefaults? = AlertSoundStore.shared) -> Bool {
        let latest = readings.filter { $0.source.isSensor && $0.date <= now && $0.date > now.addingTimeInterval(-20 * 60) }
            .max { $0.date < $1.date }
        let underFloor = (latest?.mgdl ?? .infinity) < nightFloor
        if let group = AlertSoundGroup.group(for: alert.kind), group != .fastFall {
            return AlertSoundStore.choice(group, hyperAlarms: settings.hyperAlarms, defaults: sounds)
                .isSilent(at: now, calendar: calendar)
        }
        switch alert.kind {
        case .hypoNow, .hypo, .fastFall:
            guard !underFloor else { return false }
            if alert.kind == .fastFall, AlertSoundStore.choice(.fastFall, hyperAlarms: settings.hyperAlarms, defaults: sounds)
                .isSilent(at: now, calendar: calendar) { return true }
            return !settings.nightHypoAlarms && (0..<6).contains(calendar.component(.hour, from: now))
        default:
            return false
        }
    }

    /// Alertes à afficher maintenant : entre deux vérifications, une alerte après repas n'est pas gardée
    /// plus de 3 h après sa mesure (l'app a pu rester ouverte sans nouvelle vérification).
    func displayed(at now: Date) -> [ForecastAlert] {
        // Les alertes de santé restent dans Analyse et le Bilan : pas de bandeau.
        active.filter { !$0.isHealth }.filter { alert in
            alert.readingDate.map { now < $0.addingTimeInterval(ForecastAlert.afterMealLifetime) } ?? true
        }
    }

    /// Masque le bandeau ; l'alerte ne revient pas avant une heure.
    func dismiss() {
        active = active.filter(\.isHealth)
        pinned = []
    }

    // MARK: - Contrôle après un repas (Z)

    private struct Watch: Codable {
        var mealID: UUID
        var checkAt: Date
    }

    private static let watchesKey = "mealWatches"

    private var watches: [Watch] {
        get { (defaults.data(forKey: Self.watchesKey)).flatMap { try? JSONDecoder().decode([Watch].self, from: $0) } ?? [] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.watchesKey) }
    }

    /// Le bolus est considéré comme fait à l'enregistrement du repas : contrôle prévu à `checkAt`.
    func watch(_ meal: Meal, checkAt: Date) {
        watches = watches.filter { $0.checkAt > Date.now.addingTimeInterval(-3 * 3600) } + [Watch(mealID: meal.id, checkAt: checkAt)]
        scheduleBackgroundCheck()
    }

    /// Repas arrivés à leur contrôle : alerte si la glycémie est au-dessus de la plage.
    /// Sans mesure récente du capteur, le contrôle attend la suivante (3 h au plus).
    private func checkWatchedMeals(store: Store, meals: [Meal]) -> [ForecastAlert] {
        let settings = store.settings
        var remaining: [Watch] = []
        var alerts: [ForecastAlert] = []
        for watch in watches {
            guard Date.now >= watch.checkAt else { remaining.append(watch); continue }
            guard Date.now < watch.checkAt.addingTimeInterval(3 * 3600),
                  let meal = meals.first(where: { $0.id == watch.mealID }) else { continue }
            guard let analysis = MealAnalysis.make(for: meal, meals: meals, readings: store.glucoseReadings, settings: settings),
                  let last = analysis.real.last, Date.now.timeIntervalSince(last.date) < 20 * 60 else {
                remaining.append(watch)
                continue
            }
            guard last.value > settings.rangeHigh else { continue }
            let expected = analysis.expected.min { abs($0.date.timeIntervalSince(last.date)) < abs($1.date.timeIntervalSince(last.date)) }
            let time = meal.date.formatted(date: .omitted, time: .shortened)
            let trend = GlucoseModel.trend(store.glucoseReadings.filter(\.source.isSensor).sortedByDate, unit: settings.glucoseUnit)
            // Sous la prévision et sans monter (04/12/2026, 189 mg/dL pour 369 prévus) : la descente est en cours, pas
            // d'alerte « Trop haut » ni de cause « pas assez d'insuline ».
            if let expected, last.value < expected.value * 0.85, (trend ?? 0) <= 0 { continue }
            alerts.append(ForecastAlert(
                kind: .aboveExpected,
                title: "Trop haut après le repas de \(time)",
                message: "\(settings.formatGlucose(last.value)) à \(last.date.formatted(date: .omitted, time: .shortened))"
                    + (expected.map { ", le calcul prévoyait \(settings.formatGlucose($0.value))" } ?? "")
                    + ". Touche pour voir les causes possibles.",
                causes: ForecastAlert.highCauses(meal: meal, analysis: analysis, trend: trend, settings: settings),
                steps: ForecastAlert.highSteps,
                mealID: meal.id,
                readingDate: last.date
            ))
        }
        watches = remaining
        return alerts
    }

    func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    /// App autonome seulement (sans effet dans Loop).
    /// Demande à iOS le prochain passage en arrière-plan : au contrôle du dernier repas s'il arrive
    /// avant, sinon dans 2 h. iOS choisit le moment exact, plus tard si l'iPhone économise sa batterie.
    func scheduleBackgroundCheck() {
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        let nextWatch = watches.map(\.checkAt).filter { $0 > .now }.min()
        request.earliestBeginDate = min(nextWatch ?? .distantFuture, Date(timeIntervalSinceNow: Self.backgroundInterval))
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Notification de test, depuis la Configuration.
    func sendTest() async {
        await requestAuthorization()
        await notify(ForecastAlert(kind: .hypo, title: "Test d'alerte Gluciprote", message: "Les alertes de prévision s'afficheront comme celle-ci."),
                     keepsOnScreen: false)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    /// Une notification d'alerte santé par jour au plus, et seulement pour l'app qui programme les notifications.
    private func notifyHealth(_ alerts: [ForecastAlert], settings: Settings) async {
        guard !alerts.isEmpty, NotificationRole.current == .schedules else { return }
        let lastKey = "glucoprot.health.lastNotified", eventKey = "glucoprot.health.lastEvent"
        let latest = HealthAlerts.latestEvent(vitals: HealthVitals.shared.cache,
                                              present: HealthVitals.shared.present(settings: settings), now: .now)?.date
        guard let alert = HealthAlerts.toNotify(alerts, lastNotified: defaults.object(forKey: lastKey) as? Date,
                                                lastEventNotified: defaults.object(forKey: eventKey) as? Date,
                                                latestEvent: latest, now: .now) else { return }
        defaults.set(Date.now, forKey: lastKey)
        if alert.kind == .heartEvent, let latest { defaults.set(latest, forKey: eventKey) }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.message
        content.sound = .default
        content.interruptionLevel = .active
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: HealthAlerts.prefix + alert.kind.rawValue, content: content, trigger: nil))
    }

    private func key(_ alert: ForecastAlert) -> String { Self.key(alert.kind) }

    private nonisolated static func key(_ kind: ForecastAlert.Kind) -> String { "lastAlert.\(kind.rawValue)" }

    /// Date du dernier envoi de chaque alerte de prévision (l'îlot évite d'en doubler une).
    nonisolated static func lastAlertDates(defaults: UserDefaults = .standard) -> [ForecastAlert.Kind: Date] {
        var dates: [ForecastAlert.Kind: Date] = [:]
        for kind in ForecastAlert.Kind.allCases {
            if let date = defaults.object(forKey: key(kind)) as? Date { dates[kind] = date }
        }
        return dates
    }

    private func isNew(_ alert: ForecastAlert) -> Bool {
        guard let last = defaults.object(forKey: key(alert)) as? Date else { return true }
        return Date.now.timeIntervalSince(last) > Self.repeatDelay
    }

    private func notify(_ alert: ForecastAlert, silent: Bool = false, keepsOnScreen: Bool = true) async {
        // Gardée aussi en haut de l'écran Repas jusqu'à ce qu'on la ferme (le test, non).
        if keepsOnScreen { AlertInbox.post(alert.inboxMessage, duplicateWindow: AlertInbox.duplicateWindow) }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.message + (alert.causes.first.map { "\nCause possible : \($0)" } ?? "")
        // Chute rapide et hypoglycémie ont chacune leur son, pour les reconnaître sans regarder l'écran.
        content.sound = silent ? nil : (AlertSound.sound(for: alert.kind)?.notificationSound ?? .default)
        content.interruptionLevel = silent ? .passive : .active
        let request = UNNotificationRequest(identifier: "glucoprot.\(alert.kind.rawValue)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

extension ForecastAlert {
    /// Durée maximale d'affichage d'une alerte après repas, comptée depuis la mesure qu'elle cite.
    static let afterMealLifetime: TimeInterval = 3 * 3600

    /// Une alerte après repas (« Trop haut après le repas de 19:51 ») reste-t-elle juste ? Non dès qu'une
    /// mesure plus récente du capteur est revenue dans la plage, et au plus tard 3 h après sa mesure :
    /// au-delà elle induirait en erreur. Les autres alertes (sans mesure citée) ne sont pas concernées.
    func isStillRelevant(readings: [GlucoseReading], settings: Settings, now: Date) -> Bool {
        guard let readingDate else { return true }
        guard now < readingDate.addingTimeInterval(Self.afterMealLifetime) else { return false }
        let range = settings.rangeLow...settings.rangeHigh
        return !readings.contains {
            $0.source.isSensor && $0.date > readingDate && $0.date <= now && range.contains($0.value(in: settings.glucoseUnit))
        }
    }
}

/// Affiche les notifications même quand l'app est ouverte.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// App seule : un toucher sur la notification du bilan mensuel ouvre l'onglet Analyse (qui pousse le Bilan,
    /// `MonthlyReview.shouldOpen`). Dans Loop, c'est son propre délégué ; l'ouverture se fait alors à l'apparition d'Analyse.
    var onOpenAnalysis: (() -> Void)?

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.identifier.hasPrefix(MonthlyReview.prefix) else { return }
        await MainActor.run { onOpenAnalysis?() }
    }
}

/// Coupure « Alertes » choisie dans Loop (clé partagée de l'App Group, écrite par `AlertsMuteStore` de LoopV4Kit).
/// Les notifications sont filtrées côté Loop ; ce qui sonne ou vibre SANS notification (vibration du bandeau,
/// alerte de l'îlot) doit la lire ici. L'hypo sonne toujours. Gluciprote seule : jamais coupée.
enum LoopAlertsMute {
    static let key = "loopv4.alertsMutedUntil"

    static func isMuted(now: Date = .now, defaults: UserDefaults? = UserDefaults(suiteName: AppGroup.identifier)) -> Bool {
        guard let end = defaults?.object(forKey: key) as? Date else { return false }
        return end > now
    }

    /// Alertes qui sonnent malgré la coupure (même liste que `AlertsMuteStore.keptIdentifiers`).
    static func keeps(_ kind: ForecastAlert.Kind) -> Bool { [.hypoNow, .hypo, .fastFall].contains(kind) }

    /// Mode « Toutes / Essentielles » (clé de `AlertsModeStore`, App Group). Absent, illisible ou inconnu = Toutes.
    static let modeKey = "loopv4.alertsMode"

    static func isEssentialMode(defaults: UserDefaults? = UserDefaults(suiteName: AppGroup.identifier)) -> Bool {
        defaults?.string(forKey: modeKey) == "essential"
    }

    /// Alertes qui restent essentielles (même classement que `AlertsCatalog` de LoopV4Kit) : glycémie basse réelle ou
    /// prévue, chute rapide, hyper qui dure, panne de pompe. Les autres sonnent en mode « Toutes » seulement.
    static func isEssential(_ kind: ForecastAlert.Kind) -> Bool {
        [.hypoNow, .hypo, .fastFall, .hyper, .pumpFailure].contains(kind)
    }

    /// Vrai si le mode « Essentielles » fait taire cette alerte (la notification et le journal ne sont pas touchés).
    static func silencedByMode(_ kind: ForecastAlert.Kind, defaults: UserDefaults? = UserDefaults(suiteName: AppGroup.identifier)) -> Bool {
        isEssentialMode(defaults: defaults) && !isEssential(kind)
    }
}
