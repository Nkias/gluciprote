import XCTest
@testable import GlucoprotKit

/// Export mensuel vers le Mac, bandeau d'enregistrement impossible et texte « app fermée » (V104).
final class ExportReminderTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }()

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }

    func test_planification() {
        let planned = ExportReminder.notifications(reference: date(1, 10, 22), now: date(1, 11), calendar: calendar)
        XCTAssertEqual(planned.map(\.date), (2...7).map { date($0, 10, 15) })
        XCTAssertEqual(planned.map(\.late), [false, false, true, true, true, true])
        XCTAssertEqual(planned.first?.id, "glucoprot.export.2027-02-10")
        XCTAssertEqual(ExportReminder.notifications(reference: date(1, 10, 22), now: date(2, 10, 16), calendar: calendar).first?.date,
                       date(3, 10, 15))
    }

    /// Décision de conception : les deux rappels s'affichent et sonnent, sans être urgents.
    func test_rappelsVisiblesEtSonores() {
        for late in [false, true] {
            let content = ExportReminder.content(late: late)
            XCTAssertEqual(content.sound, .default)
            XCTAssertEqual(content.interruptionLevel, .active)
        }
        XCTAssertEqual(ExportReminder.content(late: false).title, "Export mensuel vers le Mac")
        XCTAssertEqual(ExportReminder.content(late: true).title, "Aucun export depuis 3 mois")
    }

    func test_retard() {
        XCTAssertFalse(ExportReminder.isLate(reference: date(1, 10, 12), now: date(4, 9, 23, 59), calendar: calendar))
        XCTAssertTrue(ExportReminder.isLate(reference: date(1, 10, 12), now: date(4, 10), calendar: calendar))
    }

    func test_reference() throws {
        let suite = "export-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(ExportReminder.lastSuccess(defaults))
        XCTAssertEqual(ExportReminder.reference(defaults, now: date(1, 10)), date(1, 10))
        XCTAssertEqual(ExportReminder.reference(defaults, now: date(2, 1)), date(1, 10))
        defaults.set(date(3, 1), forKey: StorageKeys.lastExport)
        XCTAssertEqual(ExportReminder.reference(defaults, now: date(3, 2)), date(3, 1))
    }

    private final class NoBackup: LoopFullBackup {
        var loopVersion: String { "0" }
        var pumpDescription: String { "Aucune" }
        var cgmDescription: String { "Aucun" }
        func therapyReport() -> String { "" }
        var importBlockedReason: String? { nil }
    }

    /// Feuille fermée : aucune date. Export déjà en cours : pas de second lancement.
    @MainActor func test_partageEtSecondExport() {
        let flow = FullBackupFlow(backup: NoBackup())
        let before = flow.lastExport
        flow.shareURL = URL(fileURLWithPath: "/tmp/fictif.zip")
        flow.shareEnded(success: false)
        XCTAssertNil(flow.shareURL)
        XCTAssertEqual(flow.lastExport, before)
        XCTAssertEqual(ExportReminder.lastSuccess(), before)
        flow.busy = "Export en cours…"
        flow.export(includeKeychain: false)
        XCTAssertEqual(flow.busy, "Export en cours…")
        XCTAssertNil(flow.message)
    }

    func test_motifCourtDeLEnregistrement() {
        let error: Error = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError,
                                   userInfo: [NSLocalizedDescriptionKey: "Disque plein."])
        let reason = SaveErrorBanner.shortReason("\(error)")
        XCTAssertFalse(reason.contains("Error Domain"))
        XCTAssertFalse(reason.contains("UserInfo"))
        XCTAssertEqual(SaveErrorBanner.shortReason("fichier illisible, sa copie de côté a échoué"),
                       "fichier illisible, sa copie de côté a échoué")
        XCTAssertEqual(SaveErrorBanner.shortReason(String(repeating: "a", count: 300)).count, 100)
    }

    /// Dans Loop, aucune tâche de fond : le texte ne promet plus de réveil.
    func test_texteAppFermee() {
        XCTAssertEqual(AlertMonitor.closedAppNote(standalone: false), "App fermée : la prévision n'est plus vérifiée. Rouvre Loop.")
        XCTAssertTrue(AlertMonitor.closedAppNote(standalone: true).contains("iOS réveille Gluciprote"))
    }
}
