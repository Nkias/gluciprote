import Foundation

/// Journal d'incidents en lecture seule (V106, lot HI). Il rassemble ce qui est déjà enregistré : il n'interroge pas
/// la pompe, ne touche à aucune alarme et n'écrit rien. Chaque ligne dit sa source, sa date et ce qui manque.
struct Incident: Equatable, Identifiable {
    enum Category: String, CaseIterable {
        case sensor, pump, data, message, state

        var label: String {
            switch self {
            case .sensor: "Capteur"
            case .pump: "Lien avec la pompe"
            case .data: "Données manquantes"
            case .message: "Message"
            case .state: "Changement d’état"
            }
        }
    }

    let date: Date
    /// Fin d'une période. nil : un instant ou une période dont la fin n'est pas connue.
    var end: Date? = nil
    /// Vrai : la période dure encore.
    var ongoing = false
    /// Vrai : la période commence au bord de la fenêtre lue, son vrai début peut être plus ancien.
    var startsBeforeWindow = false
    let category: Category
    let title: String
    let source: String
    let missing: String

    var id: String { "\(category.rawValue)|\(date.timeIntervalSince1970)|\(end?.timeIntervalSince1970 ?? -1)|\(title)" }
}

/// Ligne que Loop donne en texte : sa date est écrite dans la ligne et n'existe pas séparément.
struct IncidentNote: Equatable, Identifiable {
    let category: Incident.Category
    let text: String
    let source: String

    var id: String { "\(source)|\(text)" }
}

enum Incidents {
    static let loopMissing = "Loop ne fournit pas ses données à cet écran : les lignes sur la pompe, sur la boucle et sur les changements de patch et de capteur manquent."

    struct Inputs {
        /// Mesures du capteur, telles qu'enregistrées (périodes suspectes comprises).
        var readings: [GlucoseReading] = []
        var suspectIntervals: [DateInterval] = []
        var sensorFaultySince: Date?
        var messages: [InboxMessage] = []
        /// Vrai : la liste des messages existe mais n'a pas pu être lue.
        var messagesUnreadable = false
        var pilotHistory: [PilotPeriod] = []
        var journal: Traceability.JournalState = .missing
        /// Ce que Loop fournit au rapport (pont existant), nil s'il ne fournit rien.
        var loop: CareReportLoopData?
    }

    struct Journal {
        /// Du plus récent au plus ancien, sans doublon.
        var incidents: [Incident] = []
        /// Lignes de Loop sans heure séparée.
        var notes: [IncidentNote] = []
        /// Sources absentes ou illisibles.
        var missing: [String] = []
        /// Limites que Loop annonce lui-même, telles qu'il les écrit.
        var loopLimits: [String] = []
    }

    /// Vrai si la liste des messages est présente mais illisible : des données existent, aucun message n'en a été
    /// lu (`loaded`) et elles ne se lisent pas non plus comme une liste vide.
    static func unreadable(_ messages: Data?, loaded: Int) -> Bool {
        guard let messages, loaded == 0 else { return false }
        return (try? JSONDecoder().decode([InboxMessage].self, from: messages)) == nil
    }

    /// Le journal des `days` derniers jours, jusqu'à `now`.
    static func make(_ inputs: Inputs, days: Int, now: Date) -> Journal {
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        func inWindow(_ date: Date) -> Bool { date >= since && date <= now }
        var rows: [Incident] = []
        var journal = Journal()

        // Données manquantes : périodes sans mesure du capteur.
        rows += DataQuality.gaps(inputs.readings, now: now, days: days).map {
            Incident(date: $0.start, end: $0.ongoing ? nil : $0.end, ongoing: $0.ongoing,
                     startsBeforeWindow: $0.startsBeforeWindow, category: .data, title: "Aucune mesure du capteur",
                     source: "Mesures enregistrées sur cet iPhone", missing: "La cause de l’interruption n’est pas enregistrée.")
        }

        // Capteur : déclarations de la personne.
        rows += DataQuality.suspect(inputs.suspectIntervals, now: now, days: days).map {
            Incident(date: $0.start, end: $0.end, category: .sensor, title: "Capteur jugé suspect",
                     source: "Déclaration dans Gluciprote", missing: "L’heure de la déclaration n’est pas enregistrée.")
        }
        if let faulty = inputs.sensorFaultySince {
            rows.append(Incident(date: faulty, ongoing: true, category: .sensor, title: "Capteur déclaré défaillant",
                                 source: "Déclaration de la personne, notée par Loop",
                                 missing: "Seule la déclaration en cours est donnée."))
        }

        // Messages.
        rows += inputs.messages.filter { inWindow($0.date) }.map {
            Incident(date: $0.date, category: .message, title: $0.title.isEmpty ? $0.body : $0.title,
                     source: "Messages de l’application",
                     missing: "Seuls les messages encore dans la liste sont repris (60 lignes ou 4 jours).")
        }
        if inputs.messagesUnreadable {
            journal.missing.append("La liste des messages est illisible : aucun message n’est listé.")
        }

        // Changements d'état : pilotage.
        let periods = inputs.pilotHistory.sorted { $0.start < $1.start }
        rows += zip(periods, periods.dropFirst()).filter { $0.label != $1.label && inWindow($1.start) }.map {
            Incident(date: $1.start, category: .state, title: "Pilotage : \($0.label), puis \($1.label)",
                     source: "Historique de pilotage de Loop", missing: "La raison du changement n’est pas donnée.")
        }

        // Enregistrements de repas interrompus.
        switch inputs.journal {
        case .missing:
            break
        case .unreadable:
            journal.missing.append("Le journal des étapes du repas est illisible : les enregistrements de repas interrompus ne sont pas listés.")
        case .read(let steps):
            rows += steps.failures.filter { inWindow($0.date) }.map {
                Incident(date: $0.date, category: .data, title: "Enregistrement de repas interrompu : \($0.text)",
                         source: "Journal des étapes de l’écran Repas",
                         missing: "Seul l’écran Repas note ses enregistrements interrompus.")
            }
            if steps.unreadableLines > 0 {
                journal.missing.append("Lignes illisibles dans le journal des étapes du repas : \(steps.unreadableLines).")
            }
        }

        // Ce que Loop fournit déjà au rapport pour l'équipe médicale.
        if let loop = inputs.loop {
            rows += loop.gaps.filter { $0.0.end > since && $0.0.start <= now }.map { loopGap($0.0, $0.1) }
            rows += loop.cuts.filter { ($0.end ?? now) > since && $0.start <= now }.map {
                Incident(date: $0.start, end: $0.end, ongoing: $0.end == nil, category: .state,
                         title: "Coupure ou suspension de la basale : \($0.reason)",
                         source: "Coupures et suspensions notées par Loop",
                         missing: $0.end == nil ? "La fin n’est pas notée : la coupure est donnée comme en cours."
                                                : "Loop ne donne que le début, la fin et la raison.")
            }
            rows += loop.patchChanges.filter(inWindow).map {
                Incident(date: $0, category: .pump, title: "Changement de patch", source: "Historique de la pompe lu par Loop",
                         missing: "Loop ne donne que l’heure du changement.")
            }
            rows += loop.sensorChanges.filter(inWindow).map {
                Incident(date: $0, category: .sensor, title: "Changement de capteur", source: "Journal de l’appareil de Loop",
                         missing: "Loop ne donne que l’heure. Un capteur posé sans trace dans ce journal peut manquer.")
            }
            var notes = loop.pumpAlarmLines.map {
                IncidentNote(category: .pump, text: $0, source: "Fins de basale lues dans l’historique de la pompe par Loop")
            }
            notes += loop.discrepancyLines.map {
                IncidentNote(category: .pump, text: $0, source: "Écarts relevés par la vérification de la pompe")
            }
            // « … : non journalisées » est une limite que Loop annonce, pas une alerte.
            notes += loop.alertLines.filter { !$0.hasSuffix(notLogged) }.map {
                IncidentNote(category: .message, text: $0, source: "Alertes journalisées par Loop")
            }
            var seenNotes = Set<String>()
            journal.notes = notes.filter { seenNotes.insert($0.id).inserted }
            journal.loopLimits = loop.limits + loop.alertLines.filter { $0.hasSuffix(notLogged) }
        } else {
            journal.missing.append(loopMissing)
        }

        var seen = Set<String>()
        journal.incidents = rows.filter { seen.insert($0.id).inserted }.sorted { ($0.date, $0.title) > ($1.date, $1.title) }
        return journal
    }

    private static let notLogged = "non journalisées"

    /// Période que Loop donne avec sa nature (« Pompe non lue », « Sans boucle »).
    private static func loopGap(_ interval: DateInterval, _ label: String) -> Incident {
        switch label {
        case "Pompe non lue":
            Incident(date: interval.start, end: interval.end, category: .pump, title: label,
                     source: "Historique de la pompe lu par Loop",
                     missing: "Loop ne donne que le début et la fin : la cause n’est pas donnée.")
        case "Sans boucle":
            Incident(date: interval.start, end: interval.end, category: .data,
                     title: "Aucune boucle de Loop pendant plus de 30 minutes",
                     source: "Décisions de dosage enregistrées par Loop",
                     missing: "Loop ne donne que le début et la fin : la cause n’est pas donnée.")
        default:
            Incident(date: interval.start, end: interval.end, category: .data, title: label, source: "Données de Loop",
                     missing: "Loop ne donne que le début, la fin et ce libellé.")
        }
    }
}
