import Foundation

/// Traçabilité des horodatages (V106, lot HI). Lecture seule : rien n'est écrit. Une heure que l'application
/// n'enregistre pas est dite « non enregistrée », elle n'est jamais déduite d'une autre.
enum Traceability {
    /// Début des saisies complètes. Aucune date par défaut : à régler ici si ton historique commence par des saisies partielles.
    static let completeSince = Date.distantPast
    /// Jours de repas relus.
    static let mealDays = 90

    // MARK: Heures d'une donnée

    enum Time: Equatable {
        case at(Date)
        /// La donnée elle-même manque.
        case unavailable
        /// Cette heure n'est enregistrée nulle part dans l'application.
        case notRecorded
    }

    /// Une heure et ce qu'elle désigne.
    struct Stamp: Equatable {
        let role: String
        let time: Time
    }

    struct Family: Equatable, Identifiable {
        let title: String
        let status: DataStatus
        let stamps: [Stamp]
        var id: String { title }
    }

    /// Dernière mesure du capteur et dernière glycémie saisie : l'heure de mesure est enregistrée, l'heure de
    /// réception ou de saisie ne l'est pas.
    static func measures(_ readings: [GlucoseReading], now: Date) -> [Family] {
        let sensor = DataQuality.lastSensor(readings, now: now)
        let finger = DataQuality.lastFinger(readings, now: now)
        return [
            Family(title: "Mesure du capteur", status: sensor.status,
                   stamps: [Stamp(role: "Heure de mesure", time: sensor.date.map(Time.at) ?? .unavailable),
                            Stamp(role: "Heure de réception", time: .notRecorded)]),
            Family(title: "Glycémie saisie", status: finger.status,
                   stamps: [Stamp(role: "Heure de mesure déclarée", time: finger.date.map(Time.at) ?? .unavailable),
                            Stamp(role: "Heure de saisie", time: .notRecorded)]),
        ]
    }

    // MARK: Journal des étapes du repas

    struct Failure: Equatable {
        let date: Date
        let text: String
    }

    struct Journal: Equatable {
        /// Première heure d'enregistrement de chaque repas.
        var entries: [UUID: Date] = [:]
        /// Enregistrements de repas interrompus, dans l'ordre du journal.
        var failures: [Failure] = []
        /// Lignes présentes mais illisibles : signalées, jamais devinées.
        var unreadableLines = 0
    }

    enum JournalState: Equatable {
        /// Le fichier n'existe pas : rien n'a encore été noté.
        case missing
        /// Le fichier existe, mais sa lecture a échoué.
        case unreadable
        case read(Journal)
    }

    /// Lit le journal sans rien écrire.
    static func load(_ url: URL) -> JournalState {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        return .read(parse(data))
    }

    /// Lit le contenu de `meal-steps.jsonl`.
    static func parse(_ data: Data) -> Journal {
        var journal = Journal()
        let formatter = ISO8601DateFormatter()
        for line in data.split(separator: 0x0A) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: String],
                  let at = object["at"].flatMap(formatter.date(from:)), let step = object["step"] else {
                journal.unreadableLines += 1
                continue
            }
            let detail = object["detail"] ?? ""
            if step == "save.done" {
                let words = detail.split(whereSeparator: { $0 == " " || $0 == "," })
                if let id = words.lazy.compactMap({ UUID(uuidString: String($0)) }).first, journal.entries[id] == nil {
                    journal.entries[id] = at
                }
            } else if step == "save.exit" || step == "save.split.exit" {
                // « code : message » : le code interne n'est pas montré.
                let text = detail.range(of: " : ").map { String(detail[$0.upperBound...]) } ?? detail
                journal.failures.append(Failure(date: at, text: step == "save.exit" ? text : detail))
            }
        }
        return journal
    }

    // MARK: Repas

    struct MealTrace: Equatable, Identifiable {
        let id: UUID
        /// Heure du repas telle que la personne l'a déclarée.
        let declared: Date
        /// Heure d'enregistrement notée dans le journal des étapes, nil sinon. L'heure d'une modification
        /// n'est enregistrée nulle part.
        let entered: Date?
        /// Faux : repas antérieur à cette date, quand les saisies n'étaient pas complètes.
        let complete: Bool
    }

    struct MealSummary: Equatable {
        let total: Int
        let withEntryTime: Int
        /// Repas antérieurs à cette date.
        let incomplete: Int
        var withoutEntryTime: Int { total - withEntryTime }
    }

    /// Repas déclarés depuis `since`, le plus récent d'abord.
    static func meals(_ meals: [Meal], journal: Journal, since: Date,
                      completeSince: Date = Traceability.completeSince) -> [MealTrace] {
        meals.filter { $0.date >= since }.sorted { $0.date > $1.date }.map {
            MealTrace(id: $0.id, declared: $0.date, entered: journal.entries[$0.id], complete: $0.date >= completeSince)
        }
    }

    static func summary(_ traces: [MealTrace]) -> MealSummary {
        MealSummary(total: traces.count, withEntryTime: traces.filter { $0.entered != nil }.count,
                    incomplete: traces.filter { !$0.complete }.count)
    }

    static func incompleteText(_ count: Int) -> String {
        let start = count == 1 ? "1 repas est antérieur" : "\(count) repas sont antérieurs"
        return "\(start) au début des saisies complètes : ces saisies sont incomplètes."
    }

    // MARK: Révisions des réglages

    struct Revision: Equatable, Identifiable {
        /// Heure enregistrée par Loop pour ce réglage.
        let date: Date
        let text: String
        var id: String { "\(date.timeIntervalSince1970) \(text)" }
    }

    /// Révisions des réglages notées par Loop, la plus récente d'abord. Loop commence son texte par le jour
    /// (« 25/12 : ») : ce rappel est retiré, l'heure enregistrée est montrée à part.
    static func revisions(_ changes: [(date: Date, text: String)]) -> [Revision] {
        changes.sorted { $0.date > $1.date }.map { Revision(date: $0.date, text: withoutDay($0.text)) }
    }

    private static func withoutDay(_ text: String) -> String {
        let start = text.prefix(8)
        guard start.count == 8, start.hasSuffix(" : "), start.dropLast(3).allSatisfy({ $0.isNumber || $0 == "/" }) else {
            return text
        }
        return String(text.dropFirst(8))
    }

    // MARK: Sauvegarde

    /// Export vers le Mac : l'application n'en garde que la date du dernier succès.
    struct ExportState: Equatable {
        let lastSuccess: Date?
        /// Vrai : au moins 3 mois sans export réussi (règle du rappel d'export).
        let late: Bool
    }

    static func export(lastSuccess: Date?, now: Date, calendar: Calendar = .current) -> ExportState {
        ExportState(lastSuccess: lastSuccess,
                    late: lastSuccess.map { ExportReminder.isLate(reference: $0, now: now, calendar: calendar) } ?? false)
    }
}
