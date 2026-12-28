import Foundation

// Journal de l'insuline (onglet Log). Chaque bolus et chaque basale temporaire ou coupure réellement notés dans Loop,
// qu'ils soient envoyés par Loop ou déclarés à la main (PDM, stylo, « J'ai injecté »), recopiés depuis les doses de
// Loop à chaque boucle et gardés sans limite de durée (Loop n'en garde que 7 jours). Avec les actions de la boucle
// (`LoopActionLog` : propositions, validations, simulations), ils forment l'onglet Log, exportable en CSV.
// Rien n'est supprimé sans un export qui le couvre (`purge`).

/// Une dose réelle notée dans Loop.
public struct InsulinLogEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case bolus, tempBasal, suspend
        /// Dose ajoutée ou retirée d'après la pompe (v98) : `units` porte la différence, signée.
        case pumpCorrection
    }

    /// Identifiant de la dose dans Loop (stable d'une lecture à l'autre).
    public var id: String
    public var date: Date
    /// Fin d'une basale temporaire ou d'une coupure ; nil pour un bolus.
    public var end: Date?
    public var kind: Kind
    /// Bolus : unités délivrées (sinon programmées).
    public var units: Double?
    /// Basale temporaire : débit en U/h.
    public var rate: Double?
    /// Saisie à la main (PDM, stylo, « J'ai injecté », coupure déclarée) plutôt qu'envoyée par Loop.
    public var declared: Bool
    /// Envoyée par Loop de lui-même (boucle fermée).
    public var automatic: Bool
    /// Plus dans Loop depuis cette date (dose effacée dans Loop) : gardée au journal, marquée.
    public var removedFromLoop: Date?
    /// Envoyée par Loop au simulateur de pompe : rien n'a été injecté (nil : non).
    public var simulator: Bool?
    /// Bolus programmé sur le PDM ou sur la pompe elle-même : injecté par la pompe, donc de l'insuline réelle même si
    /// Loop l'a noté « déclaré » (nil : non, ou journal d'avant la v98). Jamais retiré des calculs (v98).
    public var pumpProgrammed: Bool?
    /// Ce que la pompe en dit (v98, tâche 23) : confirmé par un enregistrement concordant, ou écart ; nil si la
    /// vérification n'a rien vu (ou journal d'avant la v98).
    public var pump: PumpDoseCheck?
    /// Ligne de correction annulée (« Annuler la correction ») : la ligne reste, marquée.
    public var correctionUndone: Bool?

    public init(id: String, date: Date, end: Date? = nil, kind: Kind, units: Double? = nil, rate: Double? = nil,
                declared: Bool, automatic: Bool = false, removedFromLoop: Date? = nil, simulator: Bool? = nil,
                pumpProgrammed: Bool? = nil, pump: PumpDoseCheck? = nil, correctionUndone: Bool? = nil) {
        self.pump = pump
        self.correctionUndone = correctionUndone
        self.pumpProgrammed = pumpProgrammed
        self.id = id
        self.date = date
        self.end = end
        self.kind = kind
        self.units = units
        self.rate = rate
        self.declared = declared
        self.automatic = automatic
        self.removedFromLoop = removedFromLoop
        self.simulator = simulator
    }

    /// Vraiment injectée (pas effacée dans Loop, pas envoyée au simulateur).
    public var injected: Bool { removedFromLoop == nil && simulator != true }

    /// « Déclaré » (fait au PDM ou au stylo), « Simulateur (rien d'injecté) », « Loop (auto) » ou « Envoyé par Loop ».
    public var origin: String {
        if kind == .pumpCorrection { return "Corrigée d'après la pompe" }
        if declared { return "Déclaré" }
        if simulator == true { return "Simulateur (rien d'injecté)" }
        return automatic ? "Loop (auto)" : "Envoyé par Loop"
    }

    /// « Bolus de 10 U », « Basale temporaire 0,5 U/h pendant 30 min », « Basale coupée pendant 1 h 15 ».
    public var summary: String {
        switch kind {
        case .bolus:
            return "Bolus de \(units.map(LoopActions.number) ?? "?") U"
        case .tempBasal:
            return "Basale temporaire \(rate.map(LoopActions.number) ?? "?") U/h" + lengthText
        case .suspend:
            return "Basale coupée" + lengthText
        case .pumpCorrection:
            // « Corrigée d'après la pompe : +1,5 U » ou « −1,5 U » (vrai signe moins) ; « (annulée) » si annulée.
            let value = units ?? 0
            let sign = value < 0 ? "\u{2212}" : "+"
            return "Corrigée d'après la pompe : \(sign)\(LoopActions.number(abs(value))) U"
                + (correctionUndone == true || removedFromLoop != nil ? " (annulée)" : "")
        }
    }

    /// Marque de la ligne dans l'onglet Log : « confirmé par la pompe » ou « écart » ; nil si la pompe n'a rien dit.
    public var pumpMark: String? { pump.map { $0.confirmed ? "confirmé par la pompe" : ($0.hasNoBolusRecord || $0.unresolvedPair ? "délivrance inconnue" : "écart") } }

    private var lengthText: String {
        guard let end, end > date else { return "" }
        return " pendant " + BasalCutPolicy.durationText(end.timeIntervalSince(date))
    }
}

/// Ce que la pompe a enregistré pour une dose de Loop (v98, vérification de la pompe).
public struct PumpDoseCheck: Codable, Equatable, Sendable {
    /// Un enregistrement de la pompe concorde avec la dose de Loop (écart sous 0,1 U).
    public var unresolvedPair: Bool { discrepancyID?.hasPrefix("ambiguous-") == true }
    public var hasNoBolusRecord: Bool {
        !confirmed && programmed == nil && (delivered == nil || delivered == 0)
            && discrepancyID?.hasPrefix("loop-") == true
    }
    public var confirmed: Bool
    /// Programmé et délivré selon la pompe (U).
    public var programmed: Double?
    public var delivered: Double?
    /// Ce que Loop comptait avant correction (jamais la valeur réécrite).
    public var loopUnits: Double?
    /// Écart relevé (`PumpCheckDiscrepancy.id`), s'il y en a un.
    public var discrepancyID: String?

    public init(confirmed: Bool, programmed: Double? = nil, delivered: Double? = nil, loopUnits: Double? = nil,
                discrepancyID: String? = nil) {
        self.confirmed = confirmed
        self.programmed = programmed
        self.delivered = delivered
        self.loopUnits = loopUnits
        self.discrepancyID = discrepancyID
    }
}

/// Une ligne du journal de l'insuline : la dose telle qu'elle est après cette écriture. « add » la première fois,
/// « edit » à chaque modification (même `id`) ; la dernière ligne d'un `id` fait foi. Rien n'est réécrit.
struct InsulinLogLine: Codable, Equatable {
    var op: String
    var entry: InsulinLogEntry
}

/// Journal de l'insuline en fichiers par jour (`<App Group>/Library/Application Support/LoopV4/insulin-log/
/// insulin-AAAA-MM-JJ.jsonl`, v98) et état de l'export (`insulin-export.json`). Écrit par Loop (file réelle du
/// fantôme) et par l'onglet Log (export, suppression) : accès sous verrou. La boucle ne touche que les 14 derniers
/// jours (`recent(days:)`, `merge`), gardés en mémoire ; l'écran et l'export relisent tout à la demande (`entries`).
/// L'ancien fichier unique `insulin-log.json` est découpé à la première ouverture, puis gardé en `.ancien`
/// seulement après une relecture complète égale.
public final class InsulinLog: @unchecked Sendable {
    /// Posté (file quelconque) quand le journal change : l'écran principal relit basale et dernier bolus.
    public static let didChange = Notification.Name("InsulinLog.didChange")
    public static let shared = InsulinLog(fileURL: GhostJournal.journalURL.deletingLastPathComponent()
        .appendingPathComponent("insulin-log.json"), actions: .shared)

    /// Format de l'ancien fichier unique.
    struct FileContent: Codable {
        var entries: [InsulinLogEntry]
        /// Tout ce qui date d'avant (ou de) ce moment a été exporté au moins une fois.
        var exportedThrough: Date?
    }

    private struct ExportState: Codable {
        var exportedThrough: Date?
    }

    /// Ancien fichier unique (`insulin-log.json`) ; nil : en mémoire seulement (tests).
    public let fileURL: URL?
    private let actions: LoopActionLog
    private let lock = NSLock()
    private let journal: DailyJournal<InsulinLogLine>?
    private var prepared = false
    private var cache: [String: InsulinLogEntry] = [:]
    private var cacheFrom: Date?
    private var exported: Date?
    private var saveError: Error?
    /// Tests : la migration écrit une ligne en moins, la vérification doit l'attraper.
    var dropLineInMigrationForTests = false

    /// Dernière erreur d'écriture (journal de Loop), y compris celle d'une écriture faite après coup.
    public var lastSaveError: Error? {
        lock.withLock {
            if let saveError { return saveError }
            return JournalWriter.lastWriteError.map { WriteFailure(text: $0) }
        }
    }

    struct WriteFailure: Error, CustomStringConvertible {
        let text: String
        var description: String { "Écriture du journal en échec : \(text)" }
    }

    /// `fileURL` nil : en mémoire seulement (tests). Sinon les fichiers de jour sont dans le dossier du même nom
    /// que `fileURL`, sans extension.
    public init(fileURL: URL?, actions: LoopActionLog) {
        self.fileURL = fileURL
        self.actions = actions
        journal = fileURL.map {
            DailyJournal(directory: $0.deletingPathExtension(), prefix: "insulin", retentionDays: nil)
        }
        if fileURL == nil { prepared = true; cacheFrom = .distantPast }
    }

    private var exportURL: URL? { journal?.directory.appendingPathComponent("insulin-export.json") }

    /// Doses du journal, de la plus ancienne à la plus récente (lecture complète, à la demande : écran et export).
    public var entries: [InsulinLogEntry] {
        lock.withLock {
            guard prepare() else { return [] }
            return allEntries().sorted { $0.date < $1.date }
        }
    }

    /// Doses des `days` derniers jours avant `now` : ce que lit la boucle (jamais plus de quelques centaines de Ko).
    public func recent(days: Double, now: Date = Date()) -> [InsulinLogEntry] {
        let from = now.addingTimeInterval(-days * 86400)
        return lock.withLock {
            guard prepare() else { return [] }
            ensureLoaded(from: from)
            return cache.values.filter { $0.date >= from }.sorted { $0.date < $1.date }
        }
    }

    public var exportedThrough: Date? {
        lock.withLock {
            guard prepare() else { return nil }
            return exported
        }
    }

    /// Dernier bolus réel (pas effacé de Loop) à `now` ou avant : les 14 derniers jours, puis tout le journal.
    public func lastBolus(before now: Date) -> InsulinLogEntry? {
        let match: (InsulinLogEntry) -> Bool = { $0.kind == .bolus && $0.injected && $0.date <= now }
        if let found = recent(days: 14, now: now).last(where: match) { return found }
        return entries.last(where: match)
    }

    /// Basale temporaire ou coupure réelle en cours à `now`.
    public func runningBasal(at now: Date) -> InsulinLogEntry? {
        recent(days: 14, now: now).last { $0.kind != .bolus && $0.injected && $0.date <= now && ($0.end ?? .distantFuture) > now }
    }

    /// Doses lues dans Loop sur [`windowStart`, `now`] : ajoutées ou mises à jour (fin d'une basale qui change).
    /// Une dose du journal dans cette fenêtre que Loop n'a plus est marquée « effacée dans Loop », jamais retirée ;
    /// si elle revient, la marque tombe. Renvoie vrai si le journal a changé. Chaque changement est une ligne
    /// ajoutée, écrite après coup par la file des journaux.
    @discardableResult
    public func merge(_ doses: [InsulinLogEntry], windowStart: Date, now: Date) -> Bool {
        let changed: Bool = lock.withLock {
            guard prepare() else { return false }
            let oldest = ([windowStart] + doses.map(\.date)).min() ?? windowStart
            ensureLoaded(from: min(oldest, now.addingTimeInterval(-14 * 86400)))
            var changed = false
            var exportChanged = false
            let seen = Set(doses.map(\.id))
            for dose in doses {
                var updated = dose
                if let existing = cache[dose.id] {
                    // Dose coupée au début de la fenêtre de lecture : son vrai début est celui déjà noté.
                    updated.date = min(existing.date, dose.date)
                    // Origine figée à la première recopie : elle ne change jamais après coup, sauf la marque
                    // « simulateur », qui ne peut qu'apparaître (rien d'injecté).
                    updated.declared = existing.declared
                    updated.automatic = existing.automatic
                    updated.pumpProgrammed = existing.pumpProgrammed
                    updated.simulator = existing.simulator == true || dose.simulator == true ? true : nil
                    // Au redémarrage, la première recopie peut précéder la lecture de la pompe.
                    // Conserver la concordance uniquement pour un bolus strictement identique.
                    if dose.kind == .bolus, dose.pump == nil, existing.kind == .bolus,
                       existing.pump?.confirmed == true, existing.removedFromLoop == nil,
                       dose.date == existing.date, dose.end == existing.end,
                       let units = dose.units, units.isFinite, units == existing.units,
                       dose.declared == existing.declared, dose.automatic == existing.automatic,
                       dose.simulator != true, existing.simulator != true {
                        updated.pump = existing.pump
                    }
                    updated.removedFromLoop = nil
                    if updated == existing { continue }
                }
                write(updated, isNew: cache[dose.id] == nil, now: now)
                cache[dose.id] = updated
                changed = true
                // Dose nouvelle ou changée, datée d'avant le dernier export (bolus noté en retard) : elle n'y est pas,
                // la date couverte recule pour qu'elle ne puisse pas être supprimée sans un nouvel export.
                if let through = exported, updated.date <= through {
                    exported = updated.date.addingTimeInterval(-1)
                    exportChanged = true
                }
            }
            // Une minute de marge au début de la fenêtre : une dose à cheval peut y être coupée ou absente.
            for (id, entry) in cache where !seen.contains(id) && entry.removedFromLoop == nil
                && entry.date >= windowStart.addingTimeInterval(60) && entry.date <= now {
                var marked = entry
                marked.removedFromLoop = now
                write(marked, isNew: false, now: now)
                cache[id] = marked
                changed = true
            }
            if exportChanged { saveExport() }
            return changed
        }
        if changed { NotificationCenter.default.post(name: Self.didChange, object: self) }
        return changed
    }

    /// Export terminé (fichier partagé ou enregistré) : tout jusqu'à `through` est couvert.
    public func markExported(through: Date) {
        lock.withLock {
            guard prepare() else { return }
            exported = max(exported ?? .distantPast, through)
            saveExport()
        }
    }

    public enum PurgeError: Error, Equatable {
        /// Rien n'a encore été exporté, ou la date choisie dépasse le dernier export.
        case notExported
    }

    /// Supprime doses et actions d'avant `cutoff`, seulement si un export les couvre. Renvoie le nombre de lignes
    /// retirées (doses, pas leurs lignes de modification).
    public func purge(before cutoff: Date) throws -> Int {
        let removed: Int = try lock.withLock {
            guard prepare() else { throw PurgeError.notExported }
            guard let through = exported, cutoff <= through else { throw PurgeError.notExported }
            let old = Set(allEntries().filter { $0.date < cutoff }.map(\.id))
            if let journal {
                if !old.isEmpty { journal.removeLines { old.contains($0.entry.id) } }
                // Relu au prochain accès.
                cache = [:]
                cacheFrom = nil
            } else {
                for id in old { cache[id] = nil }
            }
            return old.count
        }
        return removed + actions.remove(before: cutoff)
    }

    // MARK: - Fichiers (verrou pris)

    /// Appelé verrou pris. Premier accès : migration de l'ancien fichier unique, puis état de l'export. Faux si le
    /// journal n'est pas lisible pour l'instant (fichier protégé tant que l'iPhone n'a pas été déverrouillé) : rien
    /// n'est lu ni écrit, nouvel essai au prochain accès.
    private func prepare() -> Bool {
        if prepared { return true }
        guard let journal, let fileURL else { prepared = true; return true }
        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            guard migrateLegacy(from: fileURL, into: journal) else { return false }
        }
        if let exportURL, let data = try? Data(contentsOf: exportURL),
           let state = try? JSONDecoder().decode(ExportState.self, from: data) {
            exported = state.exportedThrough
        }
        prepared = true
        saveError = nil
        return true
    }

    /// Découpe l'ancien fichier en fichiers de jour, relit le résultat, et ne le met de côté (`.ancien`) que s'il est
    /// égal à l'original. Sinon les fichiers écrits sont retirés et l'ancien fichier reste en place.
    private func migrateLegacy(from legacy: URL, into journal: DailyJournal<InsulinLogLine>) -> Bool {
        guard let data = try? Data(contentsOf: legacy) else {
            saveError = UnreadableFile.Failure(path: legacy.path)
            return false
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let old = try? decoder.decode(FileContent.self, from: data) else {
            // Fichier abîmé ou d'une version plus récente : mis de côté, jamais écrasé ; le journal repart vide.
            if UnreadableFile.setAside(legacy) { return true }
            saveError = UnreadableFile.Failure(path: legacy.path)
            return false
        }
        var written: [Date] = []
        do {
            var byDay: [String: (date: Date, lines: [InsulinLogLine])] = [:]
            for entry in old.entries.sorted(by: { $0.date < $1.date }) {
                let name = DailyJournal<InsulinLogLine>.dayName(of: entry.date)
                byDay[name, default: (entry.date, [])].lines.append(InsulinLogLine(op: "add", entry: entry))
            }
            for (_, day) in byDay {
                var lines = day.lines
                if dropLineInMigrationForTests, !lines.isEmpty { lines.removeLast() }
                try journal.writeDay(day.date, lines: lines)
                written.append(day.date)
            }
            if let through = old.exportedThrough, let exportURL {
                try FileManager.default.createDirectory(at: journal.directory, withIntermediateDirectories: true)
                try JSONEncoder().encode(ExportState(exportedThrough: through)).write(to: exportURL, options: .atomic)
            }
        } catch {
            saveError = error
            undo(written, journal: journal)
            return false
        }
        // Relecture complète : mêmes doses, mêmes valeurs, même date d'export.
        let reread = Dictionary(journal.allLines().map { ($0.entry.id, $0.entry) }, uniquingKeysWith: { _, last in last })
        let original = Dictionary(old.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard reread == original else {
            saveError = UnreadableFile.Failure(path: legacy.path + " (conversion non vérifiée, ancien fichier gardé)")
            undo(written, journal: journal)
            return false
        }
        let stamp = Int(Date().timeIntervalSince1970)
        var target = legacy.appendingPathExtension("ancien")
        if FileManager.default.fileExists(atPath: target.path) { target = legacy.appendingPathExtension("ancien-\(stamp)") }
        guard (try? FileManager.default.moveItem(at: legacy, to: target)) != nil else {
            saveError = UnreadableFile.Failure(path: legacy.path)
            return false
        }
        return true
    }

    private func undo(_ days: [Date], journal: DailyJournal<InsulinLogLine>) {
        for date in days { try? FileManager.default.removeItem(at: journal.fileURL(for: date)) }
        if let exportURL { try? FileManager.default.removeItem(at: exportURL) }
    }

    /// Dernière ligne de chaque `id`, des fichiers dont le jour est ≥ celui de `from` moins un jour.
    private func ensureLoaded(from: Date) {
        if let cacheFrom, cacheFrom <= from { return }
        guard let journal else { return }
        let lines = journal.lines(from: from.addingTimeInterval(-86400), to: .distantFuture.addingTimeInterval(0))
        var loaded: [String: InsulinLogEntry] = [:]
        for line in lines { loaded[line.entry.id] = line.entry }
        // Ce qui a été écrit pendant ce temps et n'est pas encore relu reste vu : le cache garde sa version.
        for (id, entry) in cache { loaded[id] = entry }
        cache = loaded
        cacheFrom = from
    }

    private func allEntries() -> [InsulinLogEntry] {
        guard let journal else { return Array(cache.values) }
        var all: [String: InsulinLogEntry] = [:]
        for line in journal.allLines() { all[line.entry.id] = line.entry }
        for (id, entry) in cache { all[id] = entry }
        return Array(all.values)
    }

    private func write(_ entry: InsulinLogEntry, isNew: Bool, now: Date) {
        journal?.append(InsulinLogLine(op: isNew ? "add" : "edit", entry: entry), now: now)
    }

    private func saveExport() {
        guard let exportURL, let data = try? JSONEncoder().encode(ExportState(exportedThrough: exported)) else { return }
        do {
            try FileManager.default.createDirectory(at: exportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: exportURL, options: .atomic)
            saveError = nil
        } catch {
            saveError = error
        }
    }
}

/// Fichier de journal illisible : renommé « <nom>.illisible-<date>.json » à côté, pour ne jamais perdre l'historique.
enum UnreadableFile {
    struct Failure: Error, CustomStringConvertible {
        let path: String
        var description: String { "Fichier illisible, pas encore mis de côté : \(path)" }
    }

    static func setAside(_ url: URL, now: Date = Date()) -> Bool {
        let stamp = Int(now.timeIntervalSince1970)
        let target = url.deletingPathExtension().appendingPathExtension("illisible-\(stamp).json")
        return (try? FileManager.default.moveItem(at: url, to: target)) != nil
    }
}

/// (V104) Fichier d'état de dose illisible : COPIÉ (jamais déplacé) en « <nom>.illisible-<horodatage>.json » avant toute
/// réécriture. L'original reste en place : au lancement suivant, il est encore vu comme illisible, pas comme absent.
public enum UnreadableCopy {
    /// Rend la copie, nil si elle a échoué.
    @discardableResult
    public static func keep(_ url: URL, now: Date = Date()) -> URL? {
        let base = url.deletingPathExtension()
        let stamp = Int(now.timeIntervalSince1970)
        var target = base.appendingPathExtension("illisible-\(stamp).json")
        if FileManager.default.fileExists(atPath: target.path) {
            target = base.appendingPathExtension("illisible-\(stamp)-\(UUID().uuidString).json")
        }
        return (try? FileManager.default.copyItem(at: url, to: target)) != nil ? target : nil
    }
}

// MARK: - Lignes de l'onglet Log

/// Une ligne de l'onglet Log : dose réelle, ou action de la boucle (proposée, validée, simulée…).
public struct InsulinLogRow: Equatable, Sendable, Identifiable {
    public enum Category: String, Sendable, CaseIterable {
        case bolus, basal
    }

    /// Ce qui est vraiment arrivé (01/12/2026), affiché à droite de la ligne.
    public enum Delivery: String, Sendable {
        /// ✅ Délivrée par la pompe.
        case injected
        /// ✅ Basale (temporaire, coupure, programmée) mise en place par la pompe : rien n'est « injecté » à 0 U/h (04/12/2026).
        case applied
        /// 🖊 Faite au stylo ou au PDM, notée dans Loop.
        case declared
        /// ⚠️ La pompe n'a pas confirmé : peut-être injectée.
        case uncertain
        /// ❌ Rien n'est parti (proposition, refus, expiration, retenue, correction calculée, simulation).
        case notSent
        /// Décision sans dose propre (validation, arrêt de repas) : la dose envoyée a sa propre ligne.
        case none

        public var label: String? {
            switch self {
            case .injected: return "✅ Injecté"
            case .applied: return "✅ Appliqué"
            case .declared: return "🖊 Déclaré"
            case .uncertain: return "⚠️ Peut-être injecté"
            case .notSent: return "❌ Pas envoyé"
            case .none: return nil
            }
        }
    }

    public var id: String
    public var date: Date
    public var category: Category
    /// « Déclaré », « Envoyé par Loop », « Proposé par Loop », « Simulation »…
    public var origin: String
    public var summary: String
    public var units: Double?
    public var rate: Double?
    public var durationMinutes: Int?
    public var glucose: Double?
    public var mode: LoopMode?
    public var simulated: Bool
    public var detail: String
    /// Dose réelle (et pas une action de la boucle).
    public var isRealDose: Bool
    /// Bolus jamais entré dans le corps par la pompe pilotée par Loop : déclaré (stylo, PDM, mode PDM) ou envoyé au
    /// simulateur de pompe, et toujours dans Loop. Identifiant de la dose (`InsulinLogEntry.id`), seule prise pour
    /// une suppression ; nil pour tout le reste, dont les bolus délivrés par la vraie pompe.
    public var removableBolusID: String? = nil
    public var delivery: Delivery = .none
    /// Ce que la pompe en dit (v98, tâche 26) : marque « confirmé par la pompe » ou « écart » sur la ligne, détail du bolus.
    public var pump: PumpDoseCheck? = nil
    /// Ligne de correction d'après la pompe annulée : la ligne reste, marquée.
    public var correctionUndone = false
    /// Correction faite d'après la pompe : « Annuler la correction » (identifiant de l'écart).
    public var correctionDiscrepancyID: String? = nil
    /// « confirmé par la pompe » ou « écart » ; nil si la pompe n'a rien dit.
    public var pumpMark: String? { pump.map { $0.confirmed ? "confirmé par la pompe" : ($0.hasNoBolusRecord || $0.unresolvedPair ? "délivrance inconnue" : "écart") } }

    /// Durée pendant laquelle un bolus noté par erreur peut être supprimé : celle sur laquelle le journal repère une
    /// dose effacée dans Loop (fenêtre de 20 h de `GhostConnector.updateInsulinLog`), pour que la ligne soit marquée.
    public static let bolusDeletionWindow: TimeInterval = 20 * 3600

    /// Identifiant de la dose à supprimer si cette ligne est un bolus supprimable de moins de 20 h ; nil sinon.
    public func deletableBolusID(now: Date) -> String? {
        guard let id = removableBolusID, date <= now, now.timeIntervalSince(date) < Self.bolusDeletionWindow else { return nil }
        return id
    }

    /// Feuille de détail d'un bolus ou d'une correction (v98, tâche 26) : ce que la pompe en dit. Vide si la pompe n'a
    /// rien dit. « Fin (estimée) » : l'heure de fin n'est pas lue, elle est calculée à 1,5 U/min (`PumpStats`).
    public func pumpDetailLines(timeZone: TimeZone = .current) -> [(label: String, value: String)] {
        guard let pump else { return [] }
        let n: (Double) -> String = { LoopActions.number($0) + " U" }
        var lines: [(String, String)] = []
        if let programmed = pump.programmed { lines.append(("Programmé", n(programmed))) }
        if pump.unresolvedPair {
            lines.append(("Délivrance", "Inconnue, rapprochement incertain"))
        } else if pump.hasNoBolusRecord {
            lines.append(("Délivrance", "Inconnue, ligne de pompe absente"))
        } else if let delivered = pump.delivered {
            lines.append((pump.confirmed ? "Quantité Loop concordante" : "Délivré selon la pompe", n(delivered)))
        }
        if let counted = pump.loopUnits { lines.append(("Ce que Loop comptait", n(counted))) }
        lines.append(("Début", PumpCheckPolicy.hour(date, timeZone)))
        if let delivered = pump.delivered, delivered > 0, category == .bolus, !isCorrection {
            let end = date.addingTimeInterval(delivered / PumpStats.bolusRate * 60)
            lines.append(("Fin (estimée)", PumpCheckPolicy.hour(end, timeZone)))
        }
        if isCorrection { lines.append(("Correction", summary)) }
        return lines
    }

    /// Ligne « Corrigée d'après la pompe » (et pas la dose elle-même).
    public var isCorrection: Bool { origin == "Corrigée d'après la pompe" }

    public static func make(entries: [InsulinLogEntry], actions: [LoopAction], timeZone: TimeZone = .current) -> [InsulinLogRow] {
        let doses = entries.map { e in
            InsulinLogRow(id: "dose-" + e.id, date: e.date, category: (e.kind == .bolus || e.kind == .pumpCorrection) ? .bolus : .basal,
                          origin: e.origin, summary: e.summary, units: e.units,
                          rate: e.kind == .suspend ? 0 : e.rate,
                          durationMinutes: e.end.map { Int(($0.timeIntervalSince(e.date) / 60).rounded()) },
                          glucose: nil, mode: nil, simulated: e.simulator == true,
                          detail: e.removedFromLoop.map { "Effacée dans Loop le " + LoopActionsDate.dayTime($0, timeZone) } ?? "",
                          isRealDose: true,
                          removableBolusID: e.kind == .bolus && e.removedFromLoop == nil
                              && (e.declared || e.simulator == true) ? e.id : nil,
                          delivery: e.declared ? .declared : (e.injected ? (e.kind == .bolus ? Self.evidenceLabel(e.pump) : .applied) : .notSent),
                          pump: e.pump, correctionUndone: e.kind == .pumpCorrection && (e.correctionUndone == true || e.removedFromLoop != nil),
                          correctionDiscrepancyID: e.kind == .pumpCorrection ? e.pump?.discrepancyID : nil)
        }
        let loopActions = actions.map { a in
            InsulinLogRow(id: "action-" + a.id.uuidString, date: a.date,
                          category: [.basalProposed, .basalApplied, .basalCancelled].contains(a.kind) ? .basal : .bolus,
                          origin: a.simulated ? "Simulation" : (a.isLaunchedSplit ? "Validé" : origin(of: a.kind)), summary: a.summary, units: a.units,
                          rate: a.rate, durationMinutes: a.duration.map { Int(($0 / 60).rounded()) },
                          glucose: a.glucose, mode: a.mode, simulated: a.simulated, detail: a.reason, isRealDose: false,
                          delivery: a.simulated ? .notSent : (a.isLaunchedSplit ? .none : delivery(of: a.kind)))
        }
        return (doses + loopActions).sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
    }

    /// Une action de la boucle a-t-elle fait partir de l'insuline ? (la dose partie a, elle, sa propre ligne)
    static func evidenceLabel(_ check: PumpDoseCheck?) -> Delivery {
        guard let check else { return .injected }
        if check.hasNoBolusRecord || check.unresolvedPair { return .uncertain }
        if check.delivered == 0 { return .none }
        return .injected
    }

    static func delivery(of kind: LoopAction.Kind) -> Delivery {
        switch kind {
        case .bolusRefused, .bolusExpired, .bolusWithdrawn, .bolusFailed, .blocked, .mealProposed, .validationNeeded,
             .basalProposed, .mealReduced, .mealHeld:
            return .notSent
        case .correction:
            return AutomaticBolus.allowed ? .none : .notSent
        case .bolusUncertain:
            return .uncertain
        case .declaredDoseRemoved, .declaredDoseRemovalFailed, .reservoirDiscrepancy, .snackQuestion, .liveActivityFailed,
             .sensorGuardOpened, .sensorGuardResumed:
            return .none
        case .bolusValidated, .basalApplied, .basalCancelled, .mealStopped, .mealDose, .preBolus:
            return .none
        }
    }

    /// Qui est à l'origine d'une action de la boucle.
    static func origin(of kind: LoopAction.Kind) -> String {
        switch kind {
        case .mealProposed, .validationNeeded, .basalProposed: return "Proposé par Loop"
        case .bolusValidated: return "Validé"
        case .bolusRefused: return "Refusé"
        case .bolusExpired, .bolusWithdrawn, .basalCancelled, .mealStopped, .blocked, .mealReduced, .declaredDoseRemoved,
             .declaredDoseRemovalFailed, .reservoirDiscrepancy, .snackQuestion, .liveActivityFailed, .mealHeld,
             .sensorGuardOpened, .sensorGuardResumed: return "Loop"
        case .bolusFailed, .bolusUncertain: return "Envoi par Loop"
        case .correction, .mealDose, .preBolus, .basalApplied: return "Loop"
        }
    }
}

enum LoopActionsDate {
    static func dayTime(_ date: Date, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "dd/MM/yyyy HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - Export CSV

/// CSV pour Excel ou Numbers en français : séparateur « ; », virgule décimale, UTF-8 avec BOM.
public enum InsulinLogCSV {
    public static let header = ["Date", "Heure", "Type", "Origine", "Événement", "Unités (U)", "Débit (U/h)",
                                "Durée (min)", "Glycémie (mg/dL)", "Mode", "Simulation", "Détail"]

    public static func make(rows: [InsulinLogRow], timeZone: TimeZone = .current) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "fr_FR")
        day.timeZone = timeZone
        day.dateFormat = "dd/MM/yyyy"
        let time = DateFormatter()
        time.locale = Locale(identifier: "fr_FR")
        time.timeZone = timeZone
        time.dateFormat = "HH:mm"
        var lines = [header.map(field).joined(separator: ";")]
        for row in rows {
            let values: [String] = [
                day.string(from: row.date), time.string(from: row.date),
                row.category == .bolus ? "Bolus" : "Basale", row.origin, row.summary,
                row.units.map { decimal($0, 2) } ?? "", row.rate.map { decimal($0, 3) } ?? "",
                row.durationMinutes.map(String.init) ?? "", row.glucose.map { String(Int($0.rounded())) } ?? "",
                row.mode?.title ?? "", row.simulated ? "oui" : "non", row.detail,
            ]
            lines.append(values.map(field).joined(separator: ";"))
        }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Nom du fichier : « Log-insuline-2026-11-05.csv ».
    public static func fileName(now: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return "Log-insuline-\(formatter.string(from: now)).csv"
    }

    static func decimal(_ value: Double, _ digits: Int) -> String {
        guard value.isFinite else { return "" }
        return LoopActions.number(value, digits: digits)
    }

    static func field(_ text: String) -> String {
        guard text.contains(where: { $0 == ";" || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

// MARK: - Écran principal : basale en cours et dernier bolus

public struct InsulinStatus: Equatable, Sendable {
    /// « Basale 0,9 U/h (programmée) », « Basale coupée jusqu'à 14:30 (déclarée) »…
    public var basal: String
    /// « Dernier bolus 10 U à 08:09 », « Dernier bolus 2 U hier à 20:15 », ou « Aucun bolus noté ».
    public var lastBolus: String

    /// - Parameters:
    ///   - scheduledRate: basale programmée à `now` (réglages de Loop) ; nil si inconnue.
    ///   - cut: coupure déclarée ou commandée en cours (bandeau du mode).
    ///   - running: basale temporaire ou coupure réelle en cours (journal).
    public static func make(scheduledRate: Double?, cut: BasalCut?, running: InsulinLogEntry?, lastBolus: InsulinLogEntry?,
                            now: Date, timeZone: TimeZone = .current) -> InsulinStatus {
        let basal: String
        if let cut, cut.isActive(now: now) {
            basal = "Basale coupée" + (cut.plannedEnd.map { " jusqu'à " + LoopActions.time($0, timeZone) } ?? " jusqu'à reprise")
        } else if let running, running.kind == .suspend {
            basal = "Basale coupée" + (running.end.map { " jusqu'à " + LoopActions.time($0, timeZone) } ?? "")
        } else if let running, let rate = running.rate, rate.isFinite {
            basal = "Basale \(LoopActions.number(rate)) U/h (temporaire" + (running.end.map { " jusqu'à " + LoopActions.time($0, timeZone) } ?? "") + ")"
        } else if let scheduledRate, scheduledRate.isFinite {
            basal = "Basale \(LoopActions.number(scheduledRate)) U/h (programmée)"
        } else {
            basal = "Basale inconnue"
        }
        let value = LoopModeTexts.lastBolusValue(units: lastBolus?.units, date: lastBolus?.date, now: now, timeZone: timeZone)
        return InsulinStatus(basal: basal, lastBolus: "Dernier bolus " + value)
    }
}
