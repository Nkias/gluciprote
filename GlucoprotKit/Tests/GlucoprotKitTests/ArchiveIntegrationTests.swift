import GlucoprotArchive
import XCTest
@testable import GlucoprotKit

/// Branchement de l'archivage (V106, lot G) : export complet, import et journal des messages. Données fictives.
/// Aucun de ces essais ne touche au trousseau : ils portent sur les règles, que l'export et l'import appliquent.
final class ArchiveIntegrationTests: XCTestCase {
    private func item(_ service: String?) -> KeychainExport.Item {
        KeychainExport.Item(itemClass: "genp", service: service, account: "fictif", server: nil, path: nil, port: nil,
                            protocolType: nil, authenticationType: nil, securityDomain: nil, label: nil, generic: nil,
                            accessible: nil, accessGroup: nil, value: Data("fictif".utf8))
    }

    /// L'export complet part souvent vers un Drive : il ne lit jamais la clé des archives. Un fichier d'import
    /// qui prétendrait la contenir ne remplace jamais la clé en place.
    func testFullBackupNeverExportsNorRestoresTheArchiveKey() {
        XCTAssertEqual(KeychainKeyStore.service, "fr.webup.glucoprot.archive")
        XCTAssertTrue(KeychainExport.isReserved(KeychainKeyStore.service))
        XCTAssertFalse(KeychainExport.isReserved("fr.webup.glucoprot"))
        XCTAssertFalse(KeychainExport.isReserved(nil))
        let items = [item("fr.webup.glucoprot"), item(KeychainKeyStore.service), item(nil)]
        // Relecture, constat 13 : un élément sans service ne désigne rien de précis. Le remplacer
        // effacerait tous les mots de passe du même compte, clé des archives comprise : il n'est jamais écrit.
        XCTAssertEqual(KeychainExport.restorable(items), [items[0]])
        XCTAssertEqual(KeychainExport.restorable([item(KeychainKeyStore.service)]), [])
        // Même règle pour un mot de passe de site : sans serveur, rien n'est écrit.
        var site = item(nil)
        site.itemClass = "inet"
        XCTAssertEqual(KeychainExport.restorable([site]), [])
        site.server = "exemple.invalid"
        XCTAssertEqual(KeychainExport.restorable([site]), [site])
    }

    /// Relecture, constat 12 : un code lu après la fermeture de la page n'est jamais affiché.
    @MainActor
    func testARecoveryCodeReadAfterThePageClosedIsNeverShown() {
        let model = ArchiveScreenModel()
        let opening = model.masking
        model.hideSecrets()   // la page se referme, ou l'application passe à l'arrière-plan, pendant la lecture
        model.reveal(["GPK1 FICT IF00"], opening: opening)
        XCTAssertEqual(model.codes, [])
        model.reveal(["GPK1 FICT IF00"], opening: model.masking)
        XCTAssertEqual(model.codes, ["GPK1 FICT IF00"])
        model.hideSecrets()
        XCTAssertEqual(model.codes, [])
    }

    func testFullBackupLeavesTheArchiveFolderOut() throws {
        XCTAssertEqual(ArchiveCenter.exportExclusion, "Library/Application Support/GlucoprotArchive")
        XCTAssertTrue(ArchiveCenter.folder.path.hasSuffix("/" + ArchiveCenter.exportExclusion),
                      "le dossier écarté de l'export est bien celui du moteur")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("archive-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let folder = source.appendingPathComponent(ArchiveCenter.exportExclusion)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("lots"), withIntermediateDirectories: true)
        try Data("fictif".utf8).write(to: folder.appendingPathComponent("etat.json"))
        try Data("fictif".utf8).write(to: folder.appendingPathComponent("lots/gp-00000001-essai-00.gpar"))
        let neighbour = source.appendingPathComponent("Library/Application Support/Voisin")
        try FileManager.default.createDirectory(at: neighbour, withIntermediateDirectories: true)
        try Data("fictif".utf8).write(to: neighbour.appendingPathComponent("garde.json"))
        let target = root.appendingPathComponent("copie")
        _ = try FullBackup.copyTree(from: source, to: target, excluding: FullBackup.localExclusions)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent(ArchiveCenter.exportExclusion).path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: target.appendingPathComponent("Library/Application Support/Voisin/garde.json").path))
        // La source n'est jamais modifiée par la copie.
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("lots/gp-00000001-essai-00.gpar").path))
    }

    func testAlertMessagesBecomeArchiveEvents() throws {
        let suite = "archive-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(try ArchiveCenter.alertEvents(defaults), [])
        XCTAssertThrowsError(try ArchiveCenter.alertEvents(nil), "journal inaccessible : la source le dit")

        let date = Date(timeIntervalSince1970: 1_800_000_000)
        AlertInbox.post(InboxMessage(id: "fictif-1", date: date, kind: .hypo, title: "Titre fictif", body: "Texte fictif, accents : é è à ç.",
                                     urgent: true, group: "essai", opensInsulinLog: false), defaults: defaults)
        AlertInbox.post(InboxMessage(id: "fictif-2", date: date.addingTimeInterval(60), kind: .other, title: "Autre titre",
                                     body: "", urgent: false), defaults: defaults)
        let before = defaults.data(forKey: AlertInbox.listKey)
        let events = try ArchiveCenter.alertEvents(defaults)
        XCTAssertEqual(events, [
            ArchiveEvent(id: "fictif-1", date: date, kind: "message",
                         fields: ["kind": "hypo", "title": "Titre fictif", "body": "Texte fictif, accents : é è à ç.",
                                  "urgent": "oui", "group": "essai", "opensInsulinLog": "non"]),
            ArchiveEvent(id: "fictif-2", date: date.addingTimeInterval(60), kind: "message",
                         fields: ["kind": "other", "title": "Autre titre", "body": "", "urgent": "non"]),
        ])
        XCTAssertEqual(defaults.data(forKey: AlertInbox.listKey), before, "la lecture ne modifie pas le journal")

        // Un champ ajouté plus tard par l'application est archivé lui aussi, sans changer ce fichier.
        defaults.set(Data(#"[{"id":"fictif-3","date":820454400,"kind":"other","nouveau":{"a":1},"rang":3}]"#.utf8),
                     forKey: AlertInbox.listKey)
        let later = try ArchiveCenter.alertEvents(defaults)
        XCTAssertEqual(later.map(\.fields), [["kind": "other", "nouveau": #"{"a":1}"#, "rang": "3"]])
        XCTAssertEqual(later.map(\.date), [Date(timeIntervalSinceReferenceDate: 820_454_400)])

        // Liste illisible ou enregistrement sans identifiant ni date : la source le dit, rien n'est archivé à moitié.
        for unreadable in ["illisible", #"{"id":"x"}"#, #"[{"date":1}]"#, #"[{"id":"x"}]"#, #"[{"id":"x","date":true}]"#,
                           #"[{"id":"","date":1}]"#, #"[{"id":"x","date":"hier"}]"#] {
            defaults.set(Data(unreadable.utf8), forKey: AlertInbox.listKey)
            XCTAssertThrowsError(try ArchiveCenter.alertEvents(defaults), unreadable)
        }
    }

    /// Le journal des messages passe par le moteur réel, dans un dossier temporaire et avec une clé en mémoire :
    /// rien n'est lu avant l'activation, puis chaque message est archivé une fois et relu à l'identique.
    func testAlertJournalGoesThroughTheEngineOnceEach() async throws {
        let suite = "archive-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("archive-moteur-\(UUID().uuidString)")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        AlertInbox.post(InboxMessage(id: "fictif-1", date: date, kind: .hyper, title: "Titre fictif", body: "Texte fictif",
                                     urgent: false), defaults: defaults)
        let keys = MemoryKeyStore()
        let engine = ArchiveEngine(folder: root, sources: [JournalSource(id: "alertes") { try ArchiveCenter.alertEvents(UserDefaults(suiteName: suite)) }],
                                   drive: GoogleDriveDestination(), keys: keys)
        var status = try await engine.synchronize(ignoringDelays: true)
        XCTAssertTrue(status.lots.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "rien n'est écrit avant l'activation")

        try await engine.confirmRecovery(try await engine.recoveryCodes()[0])
        _ = try await engine.test(.mac)
        try await engine.setEnabled(.mac, true)
        status = try await engine.synchronize(ignoringDelays: true)
        XCTAssertEqual(status.lots.count, 1)
        status = try await engine.synchronize(ignoringDelays: true)
        XCTAssertEqual(status.lots.count, 1, "un message déjà archivé n'est pas archivé deux fois")

        AlertInbox.post(InboxMessage(id: "fictif-2", date: date.addingTimeInterval(60), kind: .hypo, title: "Second titre",
                                     body: "Second texte", urgent: true), defaults: defaults)
        status = try await engine.synchronize(ignoringDelays: true)
        XCTAssertEqual(status.lots.count, 2)
        let sample = try await engine.restoreSample()
        XCTAssertEqual(sample.lots, 2)
        XCTAssertEqual(sample.authenticated, 2)
        XCTAssertEqual(sample.eventCount, 1)
        XCTAssertEqual(sample.periodStart, date.addingTimeInterval(60))

        // Relecture complète avec la clé : les deux messages, dans l'ordre, tels que l'application les a écrits.
        let restored = try ArchiveChain.restore(folder: root.appendingPathComponent("lots"), keys: keys)
        XCTAssertEqual(restored.flatMap(\.events), try ArchiveCenter.alertEvents(defaults))
        XCTAssertEqual(AlertInbox.load(defaults).map(\.id), ["fictif-1", "fictif-2"], "le journal de l'application est intact")
    }
}
