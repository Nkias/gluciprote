import XCTest
@testable import GlucoprotKit

/// V106 lot E, page « Messages d'alerte ». Données fictives seulement.
final class AlertMessagesTests: XCTestCase {
    private var defaults: UserDefaults!
    private var archive: URL!
    private let suite = "AlertMessagesTests"
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suite)
        defaults = UserDefaults(suiteName: suite)
        archive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: archive)
        super.tearDown()
    }

    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    private func message(_ id: String, _ minutes: Double, title: String? = nil, body: String = "Fictif",
                         kind: InboxMessage.Kind = .other, group: String? = nil, toHandle: Bool? = nil) -> InboxMessage {
        InboxMessage(id: id, date: at(minutes), kind: kind, title: title ?? "Message \(id)", body: body,
                     urgent: false, group: group, toHandle: toHandle)
    }

    private func captured(_ identifier: String, _ minutes: Double, title: String, body: String = "Fictif",
                          category: String = "", silenced: Bool = false) -> InboxMessage {
        AlertMessages.captured(identifier: identifier, title: title, body: body, category: category, date: at(minutes),
                               urgent: false, silenced: silenced)
    }

    private func post(_ message: InboxMessage) {
        AlertInbox.post(message, defaults: defaults, archive: archive)
    }

    private func stored() -> [InboxMessage] { AlertInbox.load(defaults) }
    private func flags() -> InboxFlags { AlertInbox.flags(defaults) }
    private func listed(now minutes: Double) -> [MessageGroup] {
        AlertMessages.listed(stored(), flags: flags(), now: at(minutes))
    }
    private func pending(now minutes: Double) -> [InboxMessage] {
        AlertMessages.pending(stored(), flags: flags(), now: at(minutes))
    }
    private func unread(now minutes: Double) -> Int { AlertInbox.unreadCount(defaults: defaults, now: at(minutes)) }
    private func journal() -> [ArchivedMessage] { AlertInbox.journal(defaults, archive: archive) }

    // MARK: (1) Limites : 60 lignes ou 4 jours, « À traiter » conservé

    func testSoixanteLignesLesPlusAnciennesSortentEtATraiterReste() {
        post(message("traiter", 0, toHandle: true))
        for i in 1...70 { post(message("m\(i)", Double(i))) }
        let groups = listed(now: 71)
        XCTAssertEqual(groups.count, AlertMessages.limit)
        XCTAssertEqual(groups.first?.latest.id, "m70")
        XCTAssertEqual(groups.last?.latest.id, "m11")
        XCTAssertEqual(pending(now: 71).map(\.id), ["traiter"])
        // Ce qui est sorti n'est plus dans la liste, mais reste au journal.
        XCTAssertFalse(stored().contains { $0.id == "m10" })
        XCTAssertTrue(journal().contains { $0.message.id == "m10" })
    }

    func testQuatreJoursAussiPourATraiter() {
        post(message("vieux", 0))
        post(message("traiter", 0, toHandle: true))
        post(message("recent", 60))
        let later = 4 * 24 * 60 + 1.0
        XCTAssertEqual(listed(now: later).map(\.latest.id), ["recent"])
        XCTAssertTrue(pending(now: later).isEmpty)
        // Juste avant la limite, les deux y sont encore.
        XCTAssertEqual(listed(now: 4 * 24 * 60 - 1).map(\.latest.id), ["recent", "vieux"])
        XCTAssertEqual(pending(now: 4 * 24 * 60 - 1).map(\.id), ["traiter"])
        // Au message suivant, ce qui a plus de 4 jours passe au journal, « À traiter » compris.
        post(message("apres", later))
        XCTAssertEqual(Set(stored().map(\.id)), ["recent", "apres"])
        XCTAssertEqual(Set(journal().map(\.message.id)), ["vieux", "traiter", "recent", "apres"])
    }

    func testUnMessageSortiResteUneSeuleFoisDansLeJournal() {
        for i in 0..<65 { post(message("m\(i)", Double(i))) }
        let ids = journal().map(\.message.id)
        XCTAssertEqual(ids.count, 65)
        XCTAssertEqual(Set(ids).count, 65)
    }

    func testDesMessagesRegroupesComptentPourUneSeuleLigne() {
        for i in 0..<59 { post(message("m\(i)", Double(i))) }
        for i in 0..<20 { post(message("r\(i)", 100 + Double(i), title: "Capteur", body: "Signal perdu")) }
        XCTAssertEqual(listed(now: 130).count, 60)
        XCTAssertEqual(listed(now: 130).last?.latest.id, "m0")
        XCTAssertEqual(listed(now: 130).first?.count, 20)
    }

    func testUnMessageMasqueNeComptePasDansLesSoixante() {
        for i in 0..<60 { post(message("m\(i)", Double(i))) }
        AlertInbox.mask(["m30"], at: at(60), defaults: defaults)
        post(message("m60", 61))
        let ids = listed(now: 62).map(\.latest.id)
        XCTAssertEqual(ids.count, 60)
        XCTAssertEqual(ids.last, "m0")
        XCTAssertFalse(ids.contains("m30"))
    }

    /// Journal impossible à écrire : rien ne sort de la liste enregistrée, la page n'en montre toujours que 60.
    func testJournalNonEcritRienNEstPerdu() {
        for i in 0..<65 { AlertInbox.post(message("m\(i)", Double(i)), defaults: defaults, archive: nil) }
        XCTAssertEqual(stored().count, 65)
        XCTAssertEqual(listed(now: 66).count, 60)
    }

    /// Notification encore affichée par iOS, plus ancienne que ce qui est sorti de la liste : elle n'y revient pas.
    func testNotificationDejaSortieNeRevientPas() {
        for i in 0..<65 { post(message("m\(i)", Double(i))) }
        post(captured("glucoprot.x", 2, title: "Vieille notification"))
        XCTAssertFalse(stored().contains { $0.title == "Vieille notification" })
        XCTAssertEqual(journal().count, 65)
    }

    // MARK: (2) Regroupement, sauf hypoglycémie et dose

    func testIdentiquesConsecutifsRegroupes() {
        for i in 0..<3 { post(message("r\(i)", Double(i * 10), title: "Capteur", body: "Signal perdu")) }
        post(message("autre", 40))
        post(message("r3", 50, title: "Capteur", body: "Signal perdu"))
        let groups = listed(now: 60)
        XCTAssertEqual(groups.map(\.count), [1, 1, 3])
        XCTAssertEqual(groups.last?.latest.date, at(20))
        XCTAssertEqual(groups.last?.messages.map(\.id), ["r2", "r1", "r0"])
        XCTAssertEqual(AlertMessageRow.title(groups[2].latest, count: 3), "Capteur (3 fois)")
    }

    func testJamaisDeRegroupementPourUneHypoNiUneDose() {
        let cases: [(String, String, InboxMessage.Kind)] = [
            ("Hypoglycémie", "Fictif", .hypo), ("Glycémie basse", "Fictif", .other), ("Chute rapide", "Fictif", .other),
            ("Bolus envoyé", "Fictif", .loopAction), ("Correction", "1,5 U envoyées", .loopAction),
            ("Basale", "0,4 U/h pendant 30 min", .other), ("Dose à vérifier", "Fictif", .other),
            ("Correction bloquée", "Fictif", .loopAction), ("Stylo", "Injection notée", .other)]
        for (index, item) in cases.enumerated() {
            XCTAssertFalse(AlertMessages.isGroupable(message("a\(index)", 0, title: item.0, body: item.1, kind: item.2)), item.0)
        }
        XCTAssertFalse(AlertMessages.isGroupable(captured("glucoprot.fastFall", 0, title: "Alerte", body: "Fictif")))
        XCTAssertTrue(AlertMessages.isGroupable(message("c", 0, title: "Capteur", body: "Signal perdu")))
        for i in 0..<2 { post(message("h\(i)", Double(i * 10), title: "Hypoglycémie", kind: .hypo)) }
        for i in 0..<2 { post(message("d\(i)", 30 + Double(i * 10), title: "Correction", body: "1 U envoyée", kind: .loopAction)) }
        XCTAssertEqual(listed(now: 60).map(\.count), [1, 1, 1, 1])
    }

    private func simulation(_ id: String, _ minutes: Double, units: String, body: String = "Rien n'a été envoyé à la pompe.",
                            group: String? = "loop.correction") -> InboxMessage {
        message(id, minutes, title: "Simulation · Correction de \(units) U", body: body, kind: .loopAction, group: group)
    }

    /// Les simulations de la boucle (sans son, jusqu'à une par boucle, rien n'est envoyé à la pompe) qui se suivent
    /// comptent pour une ligne : elles ne chassent pas les vrais messages de la liste et ne gonflent pas le compteur.
    /// Aucune n'est effacée : toutes restent dans le détail de la ligne et dans le journal.
    func testSimulationsQuiSeSuiventComptentPourUneLigne() {
        post(message("alerte", 0, title: "Pompe", body: "Message important fictif"))
        for i in 1...70 {
            post(simulation("s\(i)", Double(i * 5), units: "0,\(i % 9 + 1)", body: "glycémie \(150 + i) mg/dL. Rien n'a été envoyé à la pompe.",
                            group: i % 2 == 0 ? "loop.correction" : "loop.basalProposed"))
        }
        let groups = listed(now: 360)
        XCTAssertEqual(groups.map(\.count), [70, 1])
        XCTAssertEqual(groups.last?.latest.id, "alerte")
        XCTAssertEqual(stored().count, 71)
        XCTAssertEqual(journal().count, 71)
        XCTAssertEqual(unread(now: 360), 2)
        XCTAssertEqual(groups.first?.isUniform, false)
        XCTAssertEqual(AlertMessageRow.title(groups[0].latest, count: 70, uniform: false),
                       "Simulation · Correction de 0,8 U (et 69 autres avant)")
        XCTAssertEqual(AlertMessageRow.title(groups[0].latest, count: 2, uniform: false),
                       "Simulation · Correction de 0,8 U (et 1 autre avant)")
    }

    /// Une simulation ne se regroupe jamais avec une vraie dose ni avec un message qui parle d'hypoglycémie ; une
    /// vraie dose arrivée entre deux simulations garde sa ligne et sa place.
    func testUneVraieDoseOuUneHypoNEstJamaisDansUnGroupeDeSimulations() {
        post(simulation("s1", 0, units: "0,4"))
        post(simulation("s2", 5, units: "0,5"))
        post(message("dose", 10, title: "Correction de 0,4 U", body: "Envoyée à la pompe.", kind: .loopAction))
        post(simulation("s3", 15, units: "0,6"))
        post(simulation("s4", 20, units: "0,3", body: "Risque d'hypo prévu. Rien n'a été envoyé à la pompe."))
        // Titre de simulation sans groupe de la boucle, puis groupe de la boucle sans titre de simulation.
        post(simulation("s5", 25, units: "0,2", group: nil))
        post(message("reelle", 30, title: "Correction de 0,2 U", body: "Envoyée à la pompe.", kind: .loopAction,
                     group: "loop.correction"))
        XCTAssertEqual(listed(now: 40).map { $0.messages.map(\.id) },
                       [["reelle"], ["s5"], ["s4"], ["s3"], ["dose"], ["s2", "s1"]])
    }

    // MARK: (3) Non lus et affichage en gris

    func testOuvertureMarqueLuSaufATraiter() {
        post(message("a", 0))
        post(message("traiter", 1, toHandle: true))
        for i in 0..<2 { post(message("r\(i)", 2 + Double(i), title: "Capteur")) }
        XCTAssertEqual(unread(now: 10), 3)
        // L'ouverture de la page.
        let opened = AlertMessages.readableOnOpen(stored(), flags: flags())
        XCTAssertEqual(Set(opened), ["a", "r0", "r1"])
        AlertInbox.markRead(opened, defaults: defaults)
        XCTAssertEqual(unread(now: 10), 1)
        XCTAssertEqual(pending(now: 10).map(\.id), ["traiter"])
        // Les lus restent dans la liste : en couleur pendant la visite, en gris ensuite.
        let groups = listed(now: 10)
        XCTAssertEqual(groups.count, 2)
        XCTAssertTrue(groups.allSatisfy { !AlertMessages.isGrey($0, flags: flags(), seenNow: Set(opened)) })
        XCTAssertTrue(groups.allSatisfy { AlertMessages.isGrey($0, flags: flags(), seenNow: []) })
        // Même demandée, la lecture d'un « À traiter » est refusée.
        AlertInbox.markRead(["traiter"], defaults: defaults)
        XCTAssertEqual(unread(now: 10), 1)
    }

    func testAncienneFermetureVautLecture() {
        post(message("a", 0))
        defaults.set(["a"], forKey: AlertInbox.dismissedKey)
        XCTAssertTrue(flags().isRead(stored()[0]))
        XCTAssertEqual(listed(now: 1).count, 1)
        XCTAssertEqual(unread(now: 1), 0)
    }

    /// Le nombre de l'écran Principal est celui des lignes en couleur de la page.
    func testUnSeulCompteDesNonLus() {
        post(message("a", 0, title: "Capteur", body: "Signal perdu"))
        post(message("b", 10, title: "Autre"))
        AlertInbox.markRead(["b"], defaults: defaults)
        post(message("c", 20, title: "Capteur", body: "Signal perdu"))
        let coloured = listed(now: 30).filter { !AlertMessages.isGrey($0, flags: flags(), seenNow: []) }
        XCTAssertEqual(coloured.count, 2)
        XCTAssertEqual(unread(now: 30), 2)
        XCTAssertEqual(AlertMessagesSettingsLink.summary(2), "2 non lus")
        XCTAssertEqual(AlertMessagesSettingsLink.summary(1), "1 non lu")
        XCTAssertEqual(AlertMessagesSettingsLink.summary(0), "")
    }

    /// « Boucle lente » de l'heure, « Archivage » du jour : le même identifiant met la ligne à jour.
    func testMemeIdentifiantRemplaceLaVersionPrecedente() {
        post(message("loopv4.timing.1", 0, title: "Boucle lente", body: "12 s"))
        post(message("loopv4.timing.1", 5, title: "Boucle lente", body: "14 s"))
        XCTAssertEqual(stored().map(\.body), ["14 s"])
        XCTAssertEqual(stored().first?.date, at(5))
    }

    // MARK: (4) Ouverture depuis une notification et depuis l'écran Principal

    func testToucherUneNotification() {
        var log = message("action.1", 0, kind: .loopAction)
        log.opensInsulinLog = true
        XCTAssertEqual(AlertMessages.tapRoute(identifier: "action.1", asksPreciseAction: false, in: [log]), .insulinLog)
        XCTAssertEqual(AlertMessages.tapRoute(identifier: "inconnu", asksPreciseAction: false, in: [log]), .messages)
        XCTAssertEqual(AlertMessages.tapRoute(identifier: "action.1", asksPreciseAction: true, in: [log]), .precise)
        // Retrouvée aussi par l'identifiant de sa notification.
        post(log)
        post(captured("loopv4.notification.1", 0.01, title: log.title, body: log.body))
        XCTAssertEqual(stored().count, 1)
        XCTAssertEqual(AlertMessages.tapRoute(identifier: "loopv4.notification.1", asksPreciseAction: false, in: stored()),
                       .insulinLog)
    }

    func testLienDeLEcranPrincipal() {
        XCTAssertFalse(AlertReviewIndex.isVisible(active: 0, toHandle: 0, unread: 0))
        XCTAssertTrue(AlertReviewIndex.isVisible(active: 1, toHandle: 0, unread: 0))
        XCTAssertTrue(AlertReviewIndex.isVisible(active: 0, toHandle: 1, unread: 0))
        XCTAssertTrue(AlertReviewIndex.isVisible(active: 0, toHandle: 0, unread: 2))
    }

    // MARK: Notifications de l'app

    func testNotificationEtMessageExpliciteComptentUneFois() {
        post(message("a1", 0, title: "Action", body: "Texte"))
        post(captured("a1", 0.1, title: "Action", body: "Texte"))
        post(captured("glucoprot.x", 10, title: "Autre"))
        post(message("b", 10.1, title: "Autre"))
        XCTAssertEqual(stored().map(\.id), ["a1", "b"])
        XCTAssertEqual(stored().map(\.notificationID), ["a1", "glucoprot.x"])
    }

    /// Envoyée, puis affichée, puis touchée une heure plus tard : la même notification, une seule ligne.
    func testNotificationRevueNeCompteQuUneFois() {
        post(captured("glucoprot.x", 0, title: "Rappel"))
        post(captured("glucoprot.x", 0.02, title: "Rappel"))
        post(captured("glucoprot.x", 0.02, title: "Rappel"))
        XCTAssertEqual(stored().count, 1)
        // Affichée avant d'être notée comme envoyée : une seule ligne aussi.
        post(captured("glucoprot.y", 10.02, title: "Autre rappel"))
        post(captured("glucoprot.y", 10, title: "Autre rappel"))
        XCTAssertEqual(stored().count, 2)
    }

    func testDeuxEnvoisDistinctsRestentDeux() {
        post(captured("glucoprot.x", 0, title: "Rappel"))
        post(captured("glucoprot.x", 30, title: "Rappel"))
        post(captured("glucoprot.x", 30.5, title: "Rappel", body: "Autre texte"))
        XCTAssertEqual(stored().count, 3)
        XCTAssertEqual(Set(stored().map(\.id)).count, 3)
    }

    /// « Apéro ou goûter ? » : la notification, puis le message explicite au texte plus long.
    func testQuestionAuTexteAllongeUneSeuleLigne() {
        post(captured("loopv4.snack", 0, title: "Apéro ou goûter ?", body: "Question fictive."))
        post(message("loopv4.action.1", 0.01, title: "Apéro ou goûter ?", body: "Question fictive. Détail du journal.",
                     kind: .loopAction))
        XCTAssertEqual(stored().map(\.body), ["Question fictive. Détail du journal."])
        XCTAssertEqual(stored().first?.notificationID, "loopv4.snack")
        // Un autre titre, ou un texte sans rapport, reste une autre ligne.
        XCTAssertFalse(AlertMessages.sameEventText(message("x", 0, title: "A", body: "Un"), message("y", 0, title: "B", body: "Un")))
        XCTAssertFalse(AlertMessages.sameEventText(message("x", 0, title: "A", body: "Un"), message("y", 0, title: "A", body: "Deux")))
        XCTAssertFalse(AlertMessages.sameEventText(message("x", 0, title: "A", body: ""), message("y", 0, title: "A", body: "Deux")))
    }

    /// Alerte de l'îlot ou de prévision : le message explicite et la notification n'ont pas toujours le même texte.
    func testAlerteEtSaNotificationUneSeuleLigne() {
        post(message("ilot", 0, title: "Glycémie basse", body: "65 mg/dL à 14:05.", kind: .hypo, group: "island.low"))
        post(captured("glucoprot.island.low", 0.01, title: "Glycémie basse : 65", body: "Touche pour afficher le suivi."))
        XCTAssertEqual(stored().count, 1)
        post(captured("glucoprot.hypo", 20, title: "Risque d'hypo", body: "Texte de la notification"))
        post(message("prevision", 20.01, title: "Risque d'hypo", body: "Texte du message", kind: .hypo, group: "forecast.hypo"))
        XCTAssertEqual(stored().map(\.id), ["ilot", "prevision"])
        XCTAssertTrue(AlertMessages.sameAlert(group: "forecast.hyper", notification: "glucoprot.hyper"))
        XCTAssertFalse(AlertMessages.sameAlert(group: "forecast.hyper", notification: "glucoprot.hypo"))
        XCTAssertFalse(AlertMessages.sameAlert(group: nil, notification: "glucoprot.hypo"))
    }

    func testNotificationSansTexteIgnoreeEtTypeReconnu() {
        XCTAssertNil(AlertInbox.capturedMessage(identifier: "badge", title: "", body: "  ", category: "", date: at(0),
                                                urgent: false, silenced: false))
        XCTAssertNotNil(AlertInbox.capturedMessage(identifier: "x", title: "Titre", body: "", category: "", date: at(0),
                                                   urgent: false, silenced: false))
        XCTAssertEqual(captured("glucoprot.hypoNow", 0, title: "Alerte").kind, .hypo)
        XCTAssertEqual(captured("loopv4.hypoGuard", 0, title: "Garde").kind, .hypo)
        XCTAssertEqual(captured("glucoprot.island.high", 0, title: "Alerte").kind, .hyper)
        XCTAssertEqual(captured("loopv4.action.1", 0, title: "Action").kind, .loopAction)
        XCTAssertEqual(captured("suivi.autre", 0, title: "Rappel").kind, .other)
    }

    /// Notification retenue par la coupure des alertes : gardée, marquée « non sonnée ».
    func testNotificationCoupeeGardeeEtMarquee() {
        post(captured("loopv4.action.1", 0, title: "Action", silenced: true))
        XCTAssertEqual(stored().first?.silenced, true)
        XCTAssertTrue(AlertMessageRow.caption(stored()[0], grey: true, handledAt: nil, now: at(1)).contains("non sonnée"))
        XCTAssertFalse(AlertMessageRow.caption(captured("x", 0, title: "A"), grey: true, handledAt: nil, now: at(1))
            .contains("non sonnée"))
        // Un message non lu de plus d'une heure le dit ; lu, il est seulement gris.
        XCTAssertTrue(AlertMessageRow.caption(stored()[0], grey: false, handledAt: nil, now: at(90)).contains("ancien"))
        XCTAssertFalse(AlertMessageRow.caption(stored()[0], grey: true, handledAt: nil, now: at(90)).contains("ancien"))
    }

    // MARK: Zone « À traiter »

    func testEcartDePompeATraiterJusquALaReponse() {
        let ask = captured("loopv4.pumpCheck.e1", 0, title: "Vérification de la pompe", body: "Écart fictif.",
                           category: AlertMessages.pumpAskCategory)
        XCTAssertEqual(ask.toHandle, true)
        XCTAssertEqual(AlertMessages.pumpCheckEntry(ask), "e1")
        // Une information de la pompe (autre catégorie) ne demande rien.
        XCTAssertNil(captured("loopv4.pumpCheck.e2", 0, title: "Vérification de la pompe", category: "loopv4.pumpCheck.info").toHandle)
        post(ask)
        // La fiche attend encore, ou le journal de Loop est inconnu : la demande reste.
        AlertInbox.resolvePumpChecks(awaiting: ["e1"], defaults: defaults, now: at(5))
        AlertInbox.resolvePumpChecks(awaiting: nil, defaults: defaults, now: at(5))
        XCTAssertEqual(pending(now: 5).count, 1)
        // Demande à peine arrivée : une minute de marge.
        AlertInbox.resolvePumpChecks(awaiting: [], defaults: defaults, now: at(0.5))
        XCTAssertEqual(pending(now: 5).count, 1)
        // La fiche n'attend plus : la demande rejoint la liste, avec la date de la réponse.
        AlertInbox.resolvePumpChecks(awaiting: ["autre"], defaults: defaults, now: at(6))
        XCTAssertTrue(pending(now: 7).isEmpty)
        XCTAssertEqual(listed(now: 7).count, 1)
        XCTAssertEqual(flags().handled[stored()[0].id], at(6))
        XCTAssertEqual(journal().first?.handledAt, at(6))
    }

    func testDoseAVerifierATraiterJusquAuBouton() {
        post(message("dose", 0, title: "Dose de repas à vérifier", body: "Texte fictif.", kind: .loopAction))
        var log = message("log", 1, title: "Dose déclarée", body: "Texte fictif.", kind: .loopAction)
        log.opensInsulinLog = true
        post(log)
        post(message("info", 2, title: "Information"))
        XCTAssertEqual(pending(now: 3).map(\.id), ["log", "dose"])
        XCTAssertEqual(listed(now: 3).map(\.latest.id), ["info"])
        // Ni l'ouverture de la page, ni « Supprimer » ne répondent à la demande.
        AlertInbox.markRead(AlertMessages.readableOnOpen(stored(), flags: flags()), defaults: defaults)
        AlertInbox.mask(["dose", "log"], at: at(3), defaults: defaults)
        XCTAssertEqual(pending(now: 4).map(\.id), ["log", "dose"])
        XCTAssertEqual(unread(now: 4), 2)
        XCTAssertTrue(flags().masked.isEmpty)
        // « C'est vérifié ».
        AlertInbox.markHandled(["dose"], at: at(5), defaults: defaults)
        XCTAssertEqual(pending(now: 6).map(\.id), ["log"])
        XCTAssertEqual(listed(now: 6).map(\.latest.id), ["info", "dose"])
        XCTAssertTrue(AlertMessageRow.caption(stored()[0], grey: true, handledAt: flags().handled["dose"], now: at(6))
            .contains("traité à"))
        // Une réponse ne s'applique qu'à une demande.
        AlertInbox.markHandled(["info"], at: at(6), defaults: defaults)
        XCTAssertNil(flags().handled["info"])
    }

    // MARK: (5) Masquage conservé et trace à l'export

    func testMasquageConserveEtTraceALExport() {
        post(message("a", 0, title: "Titre; \"cité\""))
        post(message("b", 1))
        post(captured("glucoprot.x", 2, title: "=1+1", silenced: true))
        AlertInbox.mask(["a"], at: at(3), defaults: defaults)
        // Relu comme à la réouverture de l'app.
        let reopened = UserDefaults(suiteName: suite)
        XCTAssertEqual(AlertMessages.listed(AlertInbox.load(reopened), flags: AlertInbox.flags(reopened), now: at(4))
            .map(\.latest.title), ["=1+1", "Message b"])
        let records = AlertInbox.journal(reopened, archive: archive)
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records.first { $0.message.id == "a" }?.maskedAt, at(3))
        XCTAssertNil(records.first { $0.message.id == "b" }?.maskedAt)
        let lines = AlertMessages.exportCSV(records).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0], "Date;Type;Titre;Texte;Urgent;Coupée (non sonnée);À traiter;Traité le;Masqué le;Identifiant;Notification d'origine")
        // Horodatage, texte, masquage et provenance.
        XCTAssertEqual(lines[1], "\"\(AlertMessages.exportDate(at(0)))\";\"Autre\";\"Titre; \"\"cité\"\"\";\"Fictif\";\"non\";\"non\";\"non\";\"\";\"\(AlertMessages.exportDate(at(3)))\";\"a\";\"\"")
        XCTAssertTrue(lines[2].hasSuffix(";\"\";\"\";\"b\";\"\""))
        // Un texte n'est jamais lu comme une formule par un tableur ; la notification d'origine est donnée.
        XCTAssertTrue(lines[3].contains(";\"'=1+1\";"))
        XCTAssertTrue(lines[3].contains(";\"oui\";"))
        XCTAssertTrue(lines[3].hasSuffix(";\"glucoprot.x\""))
    }

    func testMasquageGardeAuJournalApresLaSortie() {
        post(message("a", 0))
        AlertInbox.mask(["a"], at: at(1), defaults: defaults)
        post(message("b", 5 * 24 * 60))
        XCTAssertEqual(stored().map(\.id), ["b"])
        let record = journal().first { $0.message.id == "a" }
        XCTAssertEqual(record?.maskedAt, at(1))
        XCTAssertEqual(record?.message.date, at(0))
    }

    /// « Supprimer » n'écrit que la date du masquage : la liste, les lectures et les réponses ne changent pas.
    func testMasquerNEffaceRien() {
        post(message("a", 0))
        post(message("traiter", 1, toHandle: true))
        let list = defaults.data(forKey: AlertInbox.listKey)
        AlertInbox.mask(["a", "traiter", "inconnu"], at: at(2), defaults: defaults)
        XCTAssertEqual(defaults.data(forKey: AlertInbox.listKey), list)
        XCTAssertEqual(flags().masked, ["a": at(2)])
        XCTAssertTrue(flags().handled.isEmpty)
        XCTAssertTrue(flags().read.isEmpty)
        XCTAssertEqual(pending(now: 3).map(\.id), ["traiter"])
        // Masquer une seconde fois garde la première date.
        AlertInbox.mask(["a"], at: at(9), defaults: defaults)
        XCTAssertEqual(flags().masked, ["a": at(2)])
    }

    // MARK: (6) Aucune alerte retirée ni rendue muette

    func testListeDesAlertesInchangee() {
        XCTAssertEqual(AlertsOverview.scheduledAlerts(guardRules: []).map(\.id),
                       ["hypoNow", "hypo", "fastFall", "hyper", "pumpFailure", "island.low", "island.high",
                        "aboveExpected", "fastRise", "health"])
        XCTAssertEqual(AlertsOverview.scheduledAlerts(guardRules: []).map(\.ringsInEssential),
                       [true, true, true, true, true, true, true, false, false, false])
        XCTAssertEqual(AlertSwitch.allCases.map(\.rawValue),
                       ["hypoNow", "hypo", "fastFall", "hyper", "aboveExpected", "fastRise", "islandLow", "islandHigh"])
        XCTAssertTrue(AlertSwitch.allCases.allSatisfy { AlertSwitchStore.isOn($0, defaults: defaults) })
        XCTAssertEqual(ForecastAlert.Kind.allCases.count, 10)
    }

    /// Recevoir, lire, masquer ou traiter un message ne touche à aucun réglage d'alerte (coupure, mode, interrupteurs).
    func testLesMessagesNeTouchentAucunReglageDAlerte() {
        defaults.set(at(600), forKey: LoopAlertsMute.key)
        defaults.set("essential", forKey: LoopAlertsMute.modeKey)
        defaults.set(false, forKey: AlertSwitchStore.key(.fastRise))
        let inboxKeys: Set<String> = [AlertInbox.listKey, AlertInbox.readKey, AlertInbox.maskedKey, AlertInbox.handledKey,
                                      AlertInbox.evictedBeforeKey, AlertInbox.dismissedKey]
        func settings() -> NSDictionary {
            (defaults.persistentDomain(forName: suite) ?? [:]).filter { !inboxKeys.contains($0.key) } as NSDictionary
        }
        let before = settings()
        XCTAssertEqual(before.count, 3)
        for i in 0..<65 { post(message("m\(i)", Double(i))) }
        post(captured("glucoprot.hypo", 70, title: "Risque d'hypo", silenced: true))
        post(message("traiter", 71, toHandle: true))
        AlertInbox.markRead(stored().map(\.id), defaults: defaults)
        AlertInbox.mask(stored().map(\.id), at: at(72), defaults: defaults)
        AlertInbox.markHandled(["traiter"], at: at(73), defaults: defaults)
        AlertInbox.resolvePumpChecks(awaiting: [], defaults: defaults, now: at(74))
        XCTAssertEqual(settings(), before)
        XCTAssertFalse(AlertSwitchStore.isOn(.fastRise, defaults: defaults))
        XCTAssertTrue(AlertSwitchStore.isOn(.hypo, defaults: defaults))
        XCTAssertTrue(LoopAlertsMute.isMuted(now: at(100), defaults: defaults))
        XCTAssertTrue(LoopAlertsMute.isEssentialMode(defaults: defaults))
    }

    func testTitreDesJours() {
        let calendar = Calendar.current
        let now = at(0)
        XCTAssertEqual(AlertMessagesPage.dayTitle(calendar.startOfDay(for: now), now: now), "Aujourd'hui")
        XCTAssertEqual(AlertMessagesPage.dayTitle(calendar.startOfDay(for: now.addingTimeInterval(-86_400)), now: now), "Hier")
        post(message("hier", -24 * 60))
        post(message("jour", -1))
        post(message("jour2", 0))
        XCTAssertEqual(AlertMessages.days(listed(now: 0)).map(\.groups.count), [2, 1])
    }
}

#if targetEnvironment(simulator)
import SwiftUI
import UIKit

extension AlertMessagesTests {
    /// La page s'affiche avec des messages fictifs (App Group du simulateur, remis à vide ensuite) : elle dessine
    /// quelque chose, l'ouverture marque comme lu ce qui s'affiche, et la demande « à vérifier » attend toujours.
    @MainActor
    func testPageSeDessine() async throws {
        let shared = UserDefaults(suiteName: AppGroup.identifier)
        let keys = [AlertInbox.listKey, AlertInbox.readKey, AlertInbox.maskedKey, AlertInbox.handledKey,
                    AlertInbox.evictedBeforeKey]
        keys.forEach { shared?.removeObject(forKey: $0) }
        defer { keys.forEach { shared?.removeObject(forKey: $0) } }
        for minutes in [50.0, 40, 30] {
            AlertInbox.post(InboxMessage(date: .now.addingTimeInterval(-minutes * 60), kind: .other,
                                         title: "Capteur", body: "Signal perdu (essai fictif).", urgent: false),
                            defaults: shared)
        }
        AlertInbox.post(InboxMessage(kind: .hypo, title: "Risque d'hypo", body: "Message fictif.", urgent: true),
                        defaults: shared)
        AlertInbox.post(InboxMessage(kind: .loopAction, title: "Dose de repas à vérifier", body: "Demande fictive.",
                                     urgent: true), defaults: shared)
        XCTAssertEqual(AlertInbox.unreadCount(defaults: shared, now: .now), 3)

        let content = NavigationStack { AlertMessagesPage(loop: nil, modal: true, isActive: { true }) }
            .environment(Store()).environment(AlertMonitor()).environment(\.locale, Locale(identifier: "fr_FR"))
        let host = UIHostingController(rootView: content)
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 760)
        let window = UIWindow(frame: bounds)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.frame = bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 800_000_000)
        let image = UIGraphicsImageRenderer(bounds: bounds).image { context in
            host.view.layer.render(in: context.cgContext)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "V106-messages"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertGreaterThan(Self.distinctColors(image), 8, "La page ne dessine rien.")

        // L'ouverture a marqué comme lu ce qui s'affiche ; la demande « à vérifier » attend toujours sa réponse.
        let messages = AlertInbox.load(shared), flags = AlertInbox.flags(shared)
        XCTAssertEqual(AlertMessages.pending(messages, flags: flags, now: .now).map(\.title), ["Dose de repas à vérifier"])
        XCTAssertEqual(AlertMessages.readableOnOpen(messages, flags: flags), [])
        XCTAssertEqual(AlertInbox.unreadCount(defaults: shared, now: .now), 1)
    }

    /// Page restée ouverte, app en arrière-plan : un message qui arrive n'est pas marqué lu.
    @MainActor
    func testPageEnArrierePlanNeMarquePasLu() async throws {
        let shared = UserDefaults(suiteName: AppGroup.identifier)
        let keys = [AlertInbox.listKey, AlertInbox.readKey, AlertInbox.maskedKey, AlertInbox.handledKey,
                    AlertInbox.evictedBeforeKey]
        keys.forEach { shared?.removeObject(forKey: $0) }
        defer { keys.forEach { shared?.removeObject(forKey: $0) } }
        AlertInbox.post(InboxMessage(kind: .other, title: "Capteur", body: "Signal perdu (essai fictif).", urgent: false),
                        defaults: shared)
        let content = NavigationStack { AlertMessagesPage(loop: nil, modal: true, isActive: { false }) }
            .environment(Store()).environment(AlertMonitor()).environment(\.locale, Locale(identifier: "fr_FR"))
        let host = UIHostingController(rootView: content)
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 760)
        let window = UIWindow(frame: bounds)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.frame = bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(AlertInbox.unreadCount(defaults: shared, now: .now), 1)
    }

    /// Nombre de couleurs différentes sur une grille de points : une page vide n'en a qu'une.
    private static func distinctColors(_ image: UIImage) -> Int {
        guard let cg = image.cgImage, let data = cg.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return 0 }
        let step = max(1, cg.bitsPerPixel / 8)
        var colors = Set<UInt32>()
        for y in stride(from: 0, to: cg.height, by: 6) {
            for x in stride(from: 0, to: cg.width, by: 6) {
                let offset = y * cg.bytesPerRow + x * step
                colors.insert(UInt32(bytes[offset]) << 16 | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]))
            }
        }
        return colors.count
    }
}
#endif
