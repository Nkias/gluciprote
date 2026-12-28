import Foundation

// Journal des actions de la boucle (semi-fermée et fermée) : chaque injection, dose proposée, dose réduite ou
// bloquée, repas arrêté, validation demandée et changement de basale, avec l'heure, le mode et la raison. Chaque
// action est aussi annoncée à l'écran par Loop, puis reprise dans le débrief du soir. Simulée ou réelle, elle
// s'écrit de la même façon : seul `simulated` change.

/// Une action de la boucle, telle qu'annoncée et journalisée.
public struct LoopAction: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case correction, mealDose, preBolus, mealProposed, mealReduced, validationNeeded, mealStopped, blocked
        case basalProposed, basalApplied, basalCancelled
        /// Dose proposée à valider (`BolusProposals`) : validée et faite au PDM, refusée, ou expirée sans réponse.
        case bolusValidated, bolusRefused, bolusExpired
        /// Dose proposée retirée par Loop (verrou, mode changé, bolus réel noté, plus nécessaire).
        case bolusWithdrawn
        /// Dose validée que la pompe n'a pas reçue (erreur de Loop ou de la pompe).
        case bolusFailed
        /// Dose validée dont la pompe n'a pas confirmé la réception : peut-être injectée, ne rien refaire.
        case bolusUncertain
        /// Bolus déclaré retiré de Loop parce que Gluciprote pilote la pompe (v98) ; ou échec de ce retrait.
        case declaredDoseRemoved, declaredDoseRemovalFailed
        /// Écart entre l'insuline comptée par Loop et la baisse du réservoir, 15 min après un bolus (v98). Informe seulement.
        case reservoirDiscrepancy
        /// Question « Apéro ou goûter ? » posée sur une montée hors des heures habituelles (v98, R9). Informe seulement.
        case snackQuestion
        /// L'activité en direct n'a pas pu être (re)démarrée ; nouvel essai au prochain premier plan (v98). Informe seulement.
        case liveActivityFailed
        /// Dose de repas Gluciprote mise en attente pendant un bolus en cours (point 65) : ni retirée ni envoyée.
        case mealHeld
        /// Garde capteur : passage en boucle ouverte pour capteur muet ou retiré (L7-T2, point 22). Informe seulement.
        case sensorGuardOpened
        /// Garde capteur : capteur revenu, retour au mode d'avant (L7-T2, point 22). Informe seulement.
        case sensorGuardResumed
    }

    /// Chemin d'envoi d'une dose de repas (L3-T6) : écrit dans le libellé du journal.
    public enum Path: String, Codable, Sendable, CaseIterable {
        case remainderRequested, automaticPart, enteredMeal
        /// Saisie reprise par le repas automatique en cours (ligne d'information, aucune dose).
        case enteredMealTakenOver

        public var label: String {
            switch self {
            case .remainderRequested: return "reste demandé"
            case .automaticPart: return "part automatique"
            case .enteredMeal: return "repas saisi"
            case .enteredMealTakenOver: return "repas saisi repris par le repas automatique"
            }
        }
    }

    public var id = UUID()
    public var date: Date
    public var kind: Kind
    /// Mode de boucle au moment de l'action ; nil : inconnu.
    public var mode: LoopMode?
    /// Rien n'a été envoyé à la pompe.
    public var simulated: Bool
    /// Unités injectées, proposées, retirées ou bloquées selon le type.
    public var units: Double?
    /// Basale : débit en U/h (0 = coupure) et durée en secondes.
    public var rate: Double?
    public var duration: TimeInterval?
    public var glucose: Double?
    public var insulinOnBoard: Double?
    /// Raison en français, complète.
    public var reason: String
    public var algorithmVersion: String?
    /// Détail technique (calcul, plafonds, verrous), pour le journal seulement : jamais dans le texte des cartes et
    /// des notifications (R7-ter, 06/12/2026). nil : rien de plus que `reason`.
    public var detail: String?
    /// Glycémie prévue dans 30 min et dose automatique calculée au moment de la décision (R7, 06/12/2026).
    public var predicted30: Double?
    public var calculatedUnits: Double?
    /// Correction automatique de la boucle fermée (envoyée, ou « Aucune insuline envoyée ») : `reason` est alors
    /// la phrase complète de la carte, le calcul est dans `detail` (R7-ter, 06/12/2026).
    public var automatic: Bool?
    /// Chemin d'envoi (L3-T6) ; nil : action d'avant ou sans repas. Décodage tolérant (optionnel).
    public var path: Path?

    public init(date: Date, kind: Kind, mode: LoopMode?, simulated: Bool, units: Double? = nil, rate: Double? = nil,
                duration: TimeInterval? = nil, glucose: Double? = nil, insulinOnBoard: Double? = nil, reason: String,
                algorithmVersion: String? = nil, detail: String? = nil, predicted30: Double? = nil,
                calculatedUnits: Double? = nil, automatic: Bool? = nil, path: Path? = nil) {
        self.path = path
        self.automatic = automatic
        self.detail = detail
        self.predicted30 = predicted30
        self.calculatedUnits = calculatedUnits
        self.date = date
        self.kind = kind
        self.mode = mode
        self.simulated = simulated
        self.units = units
        self.rate = rate
        self.duration = duration
        self.glucose = glucose
        self.insulinOnBoard = insulinOnBoard
        self.reason = reason
        self.algorithmVersion = algorithmVersion
    }

    /// (V104) Lignes d'un bolus duo ou carré : le motif dit tout, le titre reste neutre. Jamais « validée et faite » pour un envoi
    /// reporté, ni « peut-être injectée » pour un reste annulé.
    public static let splitPrefix = "Bolus duo ou carré : "
    public var isSplit: Bool { reason.hasPrefix(Self.splitPrefix) }
    /// Lancé, ou validé sous 70 : ses envois ont leur propre ligne, celle-ci n'est ni « proposée » ni « non envoyée ».
    var isLaunchedSplit: Bool { isSplit && kind == .mealProposed }
    private var splitSummary: String {
        guard let units else { return "Bolus duo ou carré" }
        let text = Self.splitPrefix + LoopActions.number(units) + " U"
        switch kind {
        case .mealHeld: return text + " à valider"
        case .bolusRefused: return text + " annulées"
        default: return text
        }
    }

    /// « Correction de 0,4 U », « Coupure de basale 30 min »…
    public var summary: String {
        if isSplit { return splitSummary }
        let u = units.map(LoopActions.number) ?? "?"
        if automatic == true { return "Correction automatique" }
        // L3-T6 : ligne d'information, aucune dose.
        if path == .enteredMealTakenOver { return "Repas saisi repris par le repas automatique" }
        let via = path.map { " (\($0.label))" } ?? ""
        switch kind {
        // Une correction calculée par l'algorithme : ce qui part vraiment à la pompe est écrit par la boucle fermée
        // (`ClosedCorrectionPolicy`, « 0,75 U envoyés » ou « Aucune insuline envoyée »), jamais par cette ligne.
        case .correction: return "Correction de \(u) U"
        case .mealDose: return "Dose de repas de \(u) U\(via)"
        case .preBolus: return "Pré-bolus de \(u) U\(via)"
        case .mealProposed: return "Dose de repas proposée : \(u) U"
        case .mealReduced: return units.map { "Dose de repas réduite de \(LoopActions.number($0)) U" } ?? "Aucune dose de repas ajoutée"
        case .validationNeeded: return "Correction de \(u) U à valider"
        case .mealStopped: return "Repas arrêté"
        case .bolusValidated: return simulated ? "Dose de \(u) U validée (simulation, rien d'injecté)"
                                               : "Dose de \(u) U validée et faite"
        case .bolusRefused: return "Dose de \(u) U refusée\(via)"
        case .bolusExpired: return "Dose de \(u) U expirée sans réponse"
        case .bolusWithdrawn: return "Dose de \(u) U retirée"
        case .bolusFailed: return "Dose de \(u) U non envoyée\(via)\(path == nil ? "" : " : rien n'est parti")"
        case .bolusUncertain: return "Dose de \(u) U peut-être injectée"
        case .declaredDoseRemoved: return units.map { "Dose déclarée de \(LoopActions.number($0)) U non comptée" } ?? "Dose déclarée non comptée"
        case .declaredDoseRemovalFailed: return units.map { "Dose déclarée de \(LoopActions.number($0)) U : retrait impossible" } ?? "Dose déclarée : retrait impossible"
        case .reservoirDiscrepancy: return "Écart entre Loop et le réservoir de la pompe"
        case .snackQuestion: return "Montée hors repas : apéro ou goûter ?"
        case .liveActivityFailed: return "Activité en direct non démarrée"
        case .mealHeld: return units.map { "Dose de repas de \(LoopActions.number($0)) U en attente de la fin du bolus" }
            ?? "Dose de repas en attente de la fin du bolus"
        case .sensorGuardOpened: return "Passage en boucle ouverte (garde capteur)"
        case .sensorGuardResumed: return "Retour en boucle (capteur revenu)"
        case .blocked: return units.map { "Correction de \(LoopActions.number($0)) U bloquée" } ?? "Doses automatiques bloquées"
        case .basalProposed, .basalApplied, .basalCancelled:
            let what = rate.map { $0 <= 0.0001 ? "Coupure de basale" : "Basale à \(LoopActions.number($0)) U/h" } ?? "Basale"
            let length = duration.map { " pendant \(Int(($0 / 60).rounded())) min" } ?? ""
            switch kind {
            case .basalProposed: return "\(what)\(length) proposée"
            case .basalApplied: return "\(what)\(length) appliquée"
            default: return "\(what) arrêtée"
            }
        }
    }

    /// Titre de la notification : « Simulation · Correction de 0,4 U ».
    public var title: String { (simulated ? "Simulation · " : "") + summary }

    /// Corps de la notification : heure, glycémie, insuline active, raison.
    public func body(timeZone: TimeZone = .current) -> String {
        // Correction automatique de la boucle fermée : une phrase simple, déjà complète.
        if automatic == true { return LoopActions.time(date, timeZone) + " · " + reason }
        var parts = [LoopActions.time(date, timeZone)]
        if let glucose, glucose.isFinite { parts.append("glycémie \(LoopActions.number(glucose, digits: 0)) mg/dL") }
        if let insulinOnBoard, insulinOnBoard.isFinite { parts.append("insuline active \(LoopActions.number(insulinOnBoard > 0 ? insulinOnBoard : 0)) U") } // v100, point 6 : jamais négative à l'écran
        // Correction calculée : la raison technique (« Gluciprote X U, Loop Y U… ») reste au journal (`reason`), pas à l'écran.
        var text = parts.joined(separator: " · ") + (kind == .correction ? "" : ". " + reason)
        if simulated && ![.basalProposed, .basalApplied, .basalCancelled].contains(kind) {
            text += ". Rien n'a été envoyé à la pompe."
        }
        return text
    }

    /// Doit sonner : blocages, arrêts, validations ; en réel, tout. Les injections simulées s'affichent sans son.
    public var hasSound: Bool {
        // La garde capteur sonne déjà par sa propre notification : sa ligne de journal reste muette.
        (!simulated && ![.sensorGuardOpened, .sensorGuardResumed].contains(kind))
            || [.validationNeeded, .mealStopped, .blocked].contains(kind)
    }
}

public extension LoopAction {
    /// Ligne écrite quand une saisie est reprise par le repas automatique en cours : information seule, sans dose.
    /// (Type `mealDose` sans unités, `delivery` « aucune » : un nouveau type demanderait de toucher InsulinLog.)
    static func enteredMealTakenOver(date: Date, mode: LoopMode?, carbs: Double?, reason: String? = nil) -> LoopAction {
        let carbText = carbs.map { "\(LoopActions.number($0, digits: 1)) g de glucides saisis. " } ?? ""
        return LoopAction(date: date, kind: .mealDose, mode: mode, simulated: false,
                          reason: carbText + (reason ?? "La dose du repas est calculée sur la saisie ; le reste part après le délai annulable de 12 s."),
                          path: .enteredMealTakenOver)
    }
}

public extension SafetyLock {
    /// Le verrou en clair.
    var label: String {
        switch self {
        case .lowGlucose: return "glycémie sous 120"
        case .lowPrediction: return "glycémie prévue sous 90"
        case .falling: return "glycémie en baisse rapide"
        case .highIOB: return "insuline active élevée"
        case .staleGlucose: return "mesure trop ancienne"
        case .unreliableSensor: return "capteur peu fiable"
        case .pumpUncertain: return "pompe incertaine"
        case .activity: return "activité physique"
        case .night: return "nuit (0 h – 6 h)"
        case .alcohol: return "alcool (verrou supprimé le 05/12/2026)"
        }
    }
}

public enum LoopActions {
    /// Un blocage par la même cause n'est annoncé qu'une fois par 30 min.
    public static let blockedRepeat: TimeInterval = 30 * 60

    /// Actions d'une décision du moteur, comparée à la précédente (pour ne noter que ce qui change : nouvelle
    /// validation, nouveau blocage). `recentActions` : actions déjà notées, pour espacer les blocages.
    public static func derive(_ decision: GhostDecision, previous: GhostDecision?, mode: LoopMode, simulated: Bool,
                              recentActions: [LoopAction] = []) -> [LoopAction] {
        guard mode != .open, !decision.reconstructed else { return [] }
        func action(_ kind: LoopAction.Kind, _ units: Double?, _ reason: String) -> LoopAction {
            LoopAction(date: decision.date, kind: kind, mode: mode, simulated: simulated, units: units,
                       glucose: decision.glucose, insulinOnBoard: decision.insulinOnBoard, reason: reason,
                       algorithmVersion: decision.algorithmVersion)
        }
        var actions: [LoopAction] = []
        if decision.correctionUnits > 0 {
            actions.append(action(.correction, decision.correctionUnits, decision.reason))
        }
        if decision.mealUnits > 0 {
            let preBolus = decision.episode.map { $0.anticipated && $0.riseConfirmedAt == nil } ?? false
            actions.append(action(preBolus ? .preBolus : .mealDose, decision.mealUnits, decision.reason))
        }
        if decision.proposedMealUnits > 0 {
            actions.append(action(.mealProposed, decision.proposedMealUnits, decision.reason))
        }
        if let capped = decision.cappedMealUnits, capped > 0 {
            actions.append(action(.mealReduced, capped, "Plafond de 2 U par boucle (correction et repas) ; " + decision.reason))
        }
        if decision.needsValidation && previous?.needsValidation != true {
            actions.append(action(.validationNeeded, nil, decision.reason))
        }
        if let alert = decision.alert {
            actions.append(action(.mealStopped, nil, "Alerte repas : \(alert.label) ; " + decision.reason))
        }
        // Blocage : seulement si les verrous ont empêché une correction, et pas déjà annoncé pour ces verrous
        // depuis 30 min.
        if let blocked = decision.blockedCorrectionUnits, blocked > 0, !decision.locks.isEmpty {
            let causes = decision.locks.map(\.label).joined(separator: ", ")
            let reason = "Verrous : \(causes)"
            let alreadyTold = recentActions.contains {
                $0.kind == .blocked && $0.reason == reason && decision.date.timeIntervalSince($0.date) < blockedRepeat
                    && decision.date >= $0.date
            }
            if !alreadyTold {
                actions.append(action(.blocked, blocked, reason))
            }
        }
        return actions
    }

    static func number(_ value: Double) -> String { number(value, digits: 2) }

    static func number(_ value: Double, digits: Int) -> String {
        let text = String(format: "%.\(digits)f", value)
        guard digits > 0 else { return text }
        return text.replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: ".", with: ",")
    }

    static func time(_ date: Date, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

public extension MealAlert {
    /// L'alerte en clair.
    var label: String {
        switch self {
        case .falling: return "glycémie en baisse"
        case .riseStalled: return "montée arrêtée"
        case .riseTooStrong: return "montée trop forte"
        case .unusualTime: return "montée hors des heures habituelles"
        case .noRiseAtUsualTime: return "pas de montée à l'heure habituelle"
        }
    }
}

/// Journal des actions en fichiers par jour (`<App Group>/Library/Application Support/LoopV4/actions/
/// actions-AAAA-MM-JJ.jsonl`, v98), gardé sans limite de durée : rien n'en sort sans export préalable (onglet Log,
/// `InsulinLog.purge`). Écrit par Loop seulement ; lu par le débrief, l'onglet Fantôme et l'onglet Log. Une action
/// ajoutée n'écrit qu'une ligne, après coup, par la file des journaux (les deux files de Loop, fantôme et
/// propositions de basale, y écrivent sans se bloquer). L'ancien fichier unique `actions.json` est découpé à la
/// première ouverture et gardé en `.ancien` après une relecture complète égale.
public final class LoopActionLog: @unchecked Sendable {
    public static let shared = LoopActionLog(fileURL: GhostJournal.journalURL.deletingLastPathComponent()
        .appendingPathComponent("actions.json"))

    /// Ancien fichier unique ; nil : en mémoire seulement (tests).
    public let fileURL: URL?
    private let lock = NSLock()
    private let journal: DailyJournal<LoopAction>?
    private var memory: [LoopAction] = []
    private var prepared: Bool
    private var saveError: Error?
    /// Tests : la migration écrit une ligne en moins, la vérification doit l'attraper.
    var dropLineInMigrationForTests = false

    /// Dernière erreur d'écriture (journal de Loop), y compris celle d'une écriture faite après coup.
    public var lastSaveError: Error? {
        lock.withLock {
            if let saveError { return saveError }
            return JournalWriter.lastWriteError.map { InsulinLog.WriteFailure(text: $0) }
        }
    }

    /// `fileURL` nil : en mémoire seulement (tests). Sinon les fichiers de jour sont dans le dossier du même nom
    /// que `fileURL`, sans extension.
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        journal = fileURL.map {
            DailyJournal(directory: $0.deletingPathExtension(), prefix: "actions", retentionDays: nil,
                         dateOf: { $0.date })
        }
        prepared = fileURL == nil
    }

    /// Toutes les actions, de la plus ancienne à la plus récente (lecture complète, à la demande).
    public var all: [LoopAction] {
        lock.withLock {
            guard prepare(), let journal else { return memory }
            return Self.sorted(journal.allLines())
        }
    }

    /// Actions du jour local contenant `day` : seuls les fichiers de ce jour (et de ses voisins) sont lus.
    public func actions(onDayOf day: Date, timeZone: TimeZone = .current) -> [LoopAction] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        return lock.withLock {
            guard prepare(), let journal else { return memory.filter { $0.date >= start && $0.date < end }.sorted { $0.date < $1.date } }
            return Self.sorted(journal.lines(from: start, to: end).filter { $0.date < end })
        }
    }

    public func append(_ actions: [LoopAction], now: Date = Date()) {
        guard !actions.isEmpty else { return }
        lock.withLock {
            guard prepare() else { return }
            guard let journal else { memory += actions; return }
            // Fichier du jour de l'action : l'écran et le débrief la retrouvent sans lire d'autre jour.
            for action in actions { journal.append(action, now: action.date) }
        }
    }

    /// Retire les actions d'avant `cutoff` ; renvoie leur nombre. Réservé à `InsulinLog.purge`, qui vérifie l'export.
    @discardableResult
    func remove(before cutoff: Date) -> Int {
        lock.withLock {
            guard prepare() else { return 0 }
            guard let journal else {
                let kept = memory.filter { $0.date >= cutoff }
                let count = memory.count - kept.count
                memory = kept
                return count
            }
            return journal.removeLines { $0.date < cutoff }
        }
    }

    private static func sorted(_ list: [LoopAction]) -> [LoopAction] {
        list.enumerated().sorted { $0.element.date == $1.element.date ? $0.offset < $1.offset : $0.element.date < $1.element.date }
            .map(\.element)
    }

    /// Appelé verrou pris : migration de l'ancien fichier unique au premier accès. Faux si le fichier n'est pas
    /// lisible pour l'instant (iPhone pas encore déverrouillé) : rien n'est lu ni écrit, nouvel essai plus tard.
    private func prepare() -> Bool {
        if prepared { return true }
        guard let journal, let fileURL else { prepared = true; return true }
        if FileManager.default.fileExists(atPath: fileURL.path), !migrateLegacy(from: fileURL, into: journal) { return false }
        prepared = true
        saveError = nil
        return true
    }

    private func migrateLegacy(from legacy: URL, into journal: DailyJournal<LoopAction>) -> Bool {
        guard let data = try? Data(contentsOf: legacy) else {
            saveError = UnreadableFile.Failure(path: legacy.path)
            return false
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let old = try? decoder.decode([LoopAction].self, from: data) else {
            // Fichier abîmé ou d'une version plus récente : mis de côté, jamais écrasé ; le journal repart vide.
            if UnreadableFile.setAside(legacy) { return true }
            saveError = UnreadableFile.Failure(path: legacy.path)
            return false
        }
        var written: [Date] = []
        do {
            var byDay: [String: (date: Date, list: [LoopAction])] = [:]
            for action in old {
                byDay[DailyJournal<LoopAction>.dayName(of: action.date), default: (action.date, [])].list.append(action)
            }
            for (_, day) in byDay {
                var list = day.list
                if dropLineInMigrationForTests, !list.isEmpty { list.removeLast() }
                try journal.writeDay(day.date, lines: list)
                written.append(day.date)
            }
        } catch {
            saveError = error
            for date in written { try? FileManager.default.removeItem(at: journal.fileURL(for: date)) }
            return false
        }
        // Relecture complète : mêmes actions, dans le même nombre.
        let reread = journal.allLines()
        let same = reread.count == old.count
            && Dictionary(reread.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                == Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard same else {
            saveError = UnreadableFile.Failure(path: legacy.path + " (conversion non vérifiée, ancien fichier gardé)")
            for date in written { try? FileManager.default.removeItem(at: journal.fileURL(for: date)) }
            return false
        }
        var target = legacy.appendingPathExtension("ancien")
        if FileManager.default.fileExists(atPath: target.path) {
            target = legacy.appendingPathExtension("ancien-\(Int(Date().timeIntervalSince1970))")
        }
        guard (try? FileManager.default.moveItem(at: legacy, to: target)) != nil else {
            saveError = UnreadableFile.Failure(path: legacy.path)
            return false
        }
        return true
    }
}

public extension LoopAction {
    /// Ligne de départ de la garde capteur (L7-T2). `lastMeasure` nil : « — ».
    static func sensorGuardOpened(at date: Date, lastMeasure: Date?, calendar: Calendar) -> LoopAction {
        LoopAction(date: date, kind: .sensorGuardOpened, mode: .open, simulated: false,
                   reason: SensorGuard.openJournalReason(lastMeasure: lastMeasure, calendar: calendar))
    }

    /// Ligne de retour de la garde capteur (L7-T2).
    static func sensorGuardResumed(at date: Date, mode: LoopMode, calendar: Calendar) -> LoopAction {
        LoopAction(date: date, kind: .sensorGuardResumed, mode: mode, simulated: false,
                   reason: SensorGuard.resumeJournalReason(at: date, mode: mode, calendar: calendar))
    }
}
