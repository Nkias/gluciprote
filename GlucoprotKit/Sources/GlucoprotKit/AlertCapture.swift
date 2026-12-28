import Foundation
import UserNotifications

// V106 : toutes les notifications de l'app, même silencieuses, entrent dans « Messages d'alerte ». Lecture seule des
// notifications : rien n'est modifié, retardé ni retiré. Loop appelle `captureSent` après avoir confié la
// notification à iOS, jamais avant.

extension AlertInbox {
    /// Notification que l'app vient de confier à iOS (`silenced` : retenue par la coupure ou le mode des alertes).
    /// Les notifications programmées pour plus tard sont ignorées ici : elles peuvent être annulées avant d'exister,
    /// elles entrent quand iOS les a affichées (`captureDelivered`).
    public static func captureSent(_ request: UNNotificationRequest, silenced: Bool) {
        guard request.trigger == nil else { return }
        capture(request, date: .now, silenced: silenced)
    }

    /// Notification affichée ou touchée.
    public static func captureDelivered(_ notification: UNNotification) {
        capture(notification.request, date: notification.date, silenced: false)
    }

    private static func capture(_ request: UNNotificationRequest, date: Date, silenced: Bool) {
        let content = request.content
        guard let message = capturedMessage(identifier: request.identifier, title: content.title, body: content.body,
                                            category: content.categoryIdentifier, date: date,
                                            urgent: content.interruptionLevel == .timeSensitive
                                                || content.interruptionLevel == .critical,
                                            silenced: silenced) else { return }
        post(message)
    }

    /// Nil pour une notification sans texte (badge seul) : elle ne dit rien, elle n'est pas un message.
    static func capturedMessage(identifier: String, title: String, body: String, category: String, date: Date,
                                urgent: Bool, silenced: Bool) -> InboxMessage? {
        let blank = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !(blank(title) && blank(body)) else { return nil }
        return AlertMessages.captured(identifier: identifier, title: title, body: body, category: category, date: date,
                                      urgent: urgent, silenced: silenced)
    }

    /// Notifications encore dans le centre de notifications (affichées app fermée ou en arrière-plan).
    public static func syncDelivered() {
        // Le centre de notifications n'existe pas dans un lanceur de tests sans application.
        guard NSClassFromString("XCTestCase") == nil else { return }
        UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
            notifications.sorted { $0.date < $1.date }.forEach(captureDelivered)
        }
    }

    /// Notification touchée sans geste précis demandé : vrai si elle renvoie au journal de l'insuline.
    public static func tapOpensInsulinLog(identifier: String) -> Bool {
        AlertMessages.tapRoute(identifier: identifier, asksPreciseAction: false,
                               in: load(UserDefaults(suiteName: AppGroup.identifier))) == .insulinLog
    }
}
