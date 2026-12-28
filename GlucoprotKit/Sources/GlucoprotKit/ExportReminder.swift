import SwiftUI
import UserNotifications

/// Export mensuel vers le Mac (V104, décision de conception). Rien n'est effacé de l'iPhone.
enum ExportReminder {
    static let prefix = "glucoprot.export."
    static let hour = 15
    static let lateMonths = 3
    static let scheduledCount = 6
    static let changed = Notification.Name("glucoprot.export.changed")

    static var defaults: UserDefaults { UserDefaults(suiteName: AppGroup.identifier) ?? .standard }

    static func lastSuccess(_ d: UserDefaults = defaults) -> Date? { d.object(forKey: StorageKeys.lastExport) as? Date }

    /// Dernier export réussi, sinon premier passage de cette version (noté une seule fois).
    static func reference(_ d: UserDefaults = defaults, now: Date = .now) -> Date {
        if let last = lastSuccess(d) { return last }
        if let since = d.object(forKey: StorageKeys.exportTrackingSince) as? Date { return since }
        d.set(now, forKey: StorageKeys.exportTrackingSince)
        return now
    }

    static func isLate(reference: Date, now: Date, calendar: Calendar = .current) -> Bool {
        guard let limit = calendar.date(byAdding: .month, value: lateMonths, to: calendar.startOfDay(for: reference)) else { return false }
        return now >= limit
    }

    struct Planned: Equatable {
        var id: String
        var date: Date
        var late: Bool
    }

    /// Une notification par mois à 15 h après la référence ; à partir du 3e mois, c'est l'alerte.
    static func notifications(reference: Date, now: Date, calendar: Calendar = .current) -> [Planned] {
        let start = calendar.startOfDay(for: reference)
        var result: [Planned] = []
        var month = 1
        while result.count < scheduledCount && month < 240 {
            if let day = calendar.date(byAdding: .month, value: month, to: start),
               let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day), date > now {
                let c = calendar.dateComponents([.year, .month, .day], from: date)
                result.append(Planned(id: String(format: "\(prefix)%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0),
                                      date: date, late: month >= lateMonths))
            }
            month += 1
        }
        return result
    }

    /// (V104, décision de conception) Visible et audible, sans être urgent (pas de `.timeSensitive`).
    static func content(late: Bool) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = late ? "Aucun export depuis 3 mois" : "Export mensuel vers le Mac"
        content.body = late
            ? "Tes données n'ont pas été exportées vers le Mac depuis au moins 3 mois. Rien n'est effacé. Ouvre Configuration, Sauvegarde, puis « Exporter vers le Mac »."
            : "Pense à exporter tes données vers le Mac : Configuration, Sauvegarde, « Exporter vers le Mac »."
        content.sound = .default
        content.interruptionLevel = .active
        return content
    }

    static func recordSuccess(now: Date = .now) {
        defaults.set(now, forKey: StorageKeys.lastExport)
        NotificationCenter.default.post(name: changed, object: nil)
        reschedule(now: now, clearDelivered: true)
    }

    /// Dans Loop seulement : l'export complet n'existe pas dans l'app seule.
    static func reschedule(now: Date = .now, clearDelivered: Bool = false) {
        guard !Store.isStandaloneApp, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let planned = notifications(reference: reference(now: now), now: now)
        Task {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: pending)
            if clearDelivered {
                let shown = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(prefix) }
                center.removeDeliveredNotifications(withIdentifiers: shown)
            }
            for item in planned {
                let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: item.date)
                try? await center.add(UNNotificationRequest(identifier: item.id, content: content(late: item.late),
                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
            }
        }
    }
}

/// Bandeau de Suivi après 3 mois sans export. La page Sauvegarde est attachée à la liste de Suivi (`opening`) :
/// le bandeau disparaît dès l'export réussi, la page ne doit pas se refermer avec lui.
struct ExportReminderBanner: View {
    @Environment(\.loopBridge) private var loop
    @Environment(\.scenePhase) private var scenePhase
    @Binding var opening: Bool
    @State private var refresh = 0

    var body: some View {
        let _ = (scenePhase, refresh)
        if loop?.fullBackup != nil, ExportReminder.isLate(reference: ExportReminder.reference(), now: .now) {
            Section {
                Button {
                    opening = true
                } label: {
                    Label("Aucun export vers le Mac depuis 3 mois. Exporter maintenant", systemImage: "externaldrive.badge.exclamationmark")
                        .font(.subheadline)
                }
                .listRowBackground(Theme.warningSoft)
            }
            .onReceive(NotificationCenter.default.publisher(for: ExportReminder.changed)) { _ in refresh += 1 }
        }
    }
}

/// Sauvegarde › Export mensuel vers le Mac (dans Loop seulement). L'avancement s'affiche dans la rubrique
/// de l'export complet, juste en dessous.
struct ExportMonthlySection: View {
    let flow: FullBackupFlow

    var body: some View {
        Section {
            LabeledContent("Dernier export réussi", value: flow.lastExport?.formatted(date: .long, time: .shortened) ?? "Jamais")
            if ExportReminder.isLate(reference: ExportReminder.reference(), now: .now) {
                Label("Aucun export réussi depuis plus de 3 mois.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning)
            }
            Button {
                flow.export(includeKeychain: false)
            } label: {
                Label("Exporter vers le Mac", systemImage: "laptopcomputer.and.arrow.down")
            }
            .disabled(flow.busy != nil)
        } header: {
            Text("Export mensuel vers le Mac")
        } footer: {
            Text("Une fois par mois, envoie ce fichier au Mac par AirDrop. Il contient les données de Loop et de Gluciprote, photos d'assiette comprises, sans les mots de passe. Rien n'est effacé de l'iPhone. L'application sait que le partage a abouti mais ne peut pas vérifier que le fichier est bien sur le Mac.")
        }
    }
}
