import Foundation

// Détecteurs de repas en production (mission du 05/12/2026) : à chaque boucle, la référence et les variantes CUSUM
// tournent SÉPARÉMENT, en observation. Leurs détections sont journalisées pour comparaison (onglet Fantôme,
// prévisions de Gluciprote). Aucune dose n'en dépend, sauf si l'utilisateur choisit un détecteur pour la décision
// (`MealDetectorChoiceStore`, protégé par Face ID) : il ne remplace alors que la confirmation de la montée dans
// `MealPlanner`, tous les plafonds et verrous restant ceux d'aujourd'hui.

/// Choix du détecteur qui alimente la décision de repas. Défaut : la référence (comportement inchangé).
public final class MealDetectorChoiceStore: @unchecked Sendable {
    public static var defaultURL: URL {
        GhostJournal.journalURL.deletingLastPathComponent().appendingPathComponent("meal-detector-choice.json")
    }

    struct Content: Codable {
        var choice: MealDetectorChoice
        var changedAt: Date
        /// Détecteur choisi avant : retour en un geste.
        var previous: MealDetectorChoice?
    }

    public let fileURL: URL
    public init(fileURL: URL = MealDetectorChoiceStore.defaultURL) { self.fileURL = fileURL }

    private var content: Content? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(Content.self, from: data)
    }

    /// Fichier absent ou illisible : la référence.
    public var choice: MealDetectorChoice { content?.choice ?? .reference }
    public var previous: MealDetectorChoice? { content?.previous }
    public var changedAt: Date? { content?.changedAt }

    /// À appeler seulement après Face ID (l'interface s'en charge).
    public func set(_ choice: MealDetectorChoice, now: Date = Date()) throws {
        let current = self.choice
        let new = Content(choice: choice, changedAt: now, previous: current == choice ? content?.previous : current)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(new).write(to: fileURL, options: .atomic)
    }
}

/// Conditions de passage conseillées (affichées, vérifiées avant de proposer le mode suivant). Elles informent ;
/// la décision appartient à l'utilisateur.
public struct MealDetectorReadiness: Equatable, Sendable {
    public static let minimumGhostDays = 14.0
    public static let minimumEvaluatedMeals = 30
    public static let maximumFalsePerDay = 1.0

    public var ghostDays: Double
    public var evaluatedMeals: Int
    public var falsePerDay: Double
    /// Hypoglycémies (< 70) dans les 4 h après une détection qui aurait déclenché une dose simulée.
    public var hyposAfterDetection: Int

    public var unmet: [String] {
        var out: [String] = []
        if ghostDays < Self.minimumGhostDays { out.append("au moins \(Int(Self.minimumGhostDays)) jours en observation (\(Int(ghostDays)) aujourd'hui)") }
        if evaluatedMeals < Self.minimumEvaluatedMeals { out.append("au moins \(Self.minimumEvaluatedMeals) repas évalués (\(evaluatedMeals))") }
        if falsePerDay > Self.maximumFalsePerDay { out.append("au plus 1 fausse alarme par jour (\(String(format: "%.1f", falsePerDay)))") }
        if hyposAfterDetection > 0 { out.append("aucune hypo après une décision simulée (\(hyposAfterDetection))") }
        return out
    }

    public var isMet: Bool { unmet.isEmpty }

    /// Calcul à partir du journal des détections et des repas saisis (même appariement que le banc d'essai).
    public static func make(detector: String, detections: [MealDetection], meals: [EnteredMeal],
                            glucose: [GlucosePoint], firstObservation: Date?, now: Date) -> MealDetectorReadiness {
        let mine = detections.filter { $0.detector == detector }
        let days = firstObservation.map { now.timeIntervalSince($0) / 86400 } ?? 0
        let truth = MealDetectorBench.truth(meals).filter { meal in
            meal.carbs >= MealDetectorBench.minTruthCarbs && (firstObservation.map { meal.date >= $0 } ?? false)
        }
        let falseOnes = mine.filter { d in
            !meals.contains { d.detectedAt >= $0.date.addingTimeInterval(-MealDetectorBench.matchBefore)
                && d.detectedAt <= $0.date.addingTimeInterval(MealDetectorBench.matchAfter) }
        }
        let hypos = mine.filter { d in
            glucose.contains { $0.date >= d.detectedAt && $0.date <= d.detectedAt.addingTimeInterval(4 * 3600) && $0.mgdl < 70 }
        }.count
        return MealDetectorReadiness(ghostDays: days, evaluatedMeals: truth.count,
                                     falsePerDay: days > 0 ? Double(falseOnes.count) / max(days, 1) : 0,
                                     hyposAfterDetection: hypos)
    }
}

/// Fait tourner le registre à chaque boucle, garde l'état des détecteurs et le journal des détections.
/// Depuis la v98, l'état des détecteurs (petit) est réécrit dans `meal-detections.json` et le reste est en fichiers
/// par jour dans `meal-detector/` : détections (`detections-AAAA-MM-JJ.jsonl`, une ligne par détection nouvelle ou
/// mise à jour, la dernière fait foi), repas vus (`meals-…`) et détections suivies d'une hypo (`hypos-…`). L'ancien
/// fichier unique, qui contenait tout, est converti à la première ouverture : copié en `.ancien` d'abord, relu après
/// conversion, réécrit en petit seulement si la relecture est égale.
public final class MealDetectorObserver: @unchecked Sendable {
    public static let shared = MealDetectorObserver()
    static let retentionDays = 365.0

    /// État gardé dans `meal-detections.json`. Les clés `detections`, `meals` et `hypoAfter` n'existent plus que dans
    /// l'ancien format (converti à la première ouverture).
    struct Persisted: Codable {
        /// États des détecteurs, ancien format (JSON brut). Relus, jamais réécrits : voir `zippedStates`.
        var states: [String: Data] = [:]
        /// États des détecteurs compressés (v98) : l'historique du lisseur pèse plus de 600 Ko en JSON brut, quatre
        /// fois moins une fois compressé, à réécrire à chaque boucle.
        var zippedStates: [String: Data]?
        var detections: [MealDetection]? = []
        var firstObservation: Date?
        /// Repas saisis vus pendant l'observation (pour les conditions de passage).
        var meals: [EnteredMeal]? = []
        /// Détections suivies d'une glycémie < 70 dans les 4 h.
        var hypoAfter: Set<UUID>? = []
    }

    struct HypoLine: Codable, Equatable { var id: UUID }

    private let lock = NSLock()
    private let directory: URL
    private var registry: MealDetectorRegistry?
    private var loadedSettings: MealDetectorSettings?
    /// Dernier remplacement des paramètres en cours de marche : les détections d'avant ne sont plus servies.
    private var reloadedAt: Date?
    public var observationSettings: MealDetectorSettings? { lock.withLock { loadedSettings } }
    private var persisted: Persisted?
    private var blocked = false
    private var lastPurgeDay: String?
    /// Détections des deux derniers fichiers, par identifiant.
    private var recent: [UUID: MealDetection]?
    private var knownMeals: [EnteredMeal]?
    private var knownHypos: Set<UUID>?
    private let detectionsJournal: DailyJournal<MealDetection>
    private let mealsJournal: DailyJournal<EnteredMeal>
    private let hyposJournal: DailyJournal<HypoLine>

    public init(directory: URL = GhostJournal.journalURL.deletingLastPathComponent()) {
        self.directory = directory
        let days = directory.appendingPathComponent("meal-detector", isDirectory: true)
        detectionsJournal = DailyJournal(directory: days, prefix: "detections", retentionDays: Self.retentionDays)
        mealsJournal = DailyJournal(directory: days, prefix: "meals", retentionDays: Self.retentionDays)
        hyposJournal = DailyJournal(directory: days, prefix: "hypos", retentionDays: Self.retentionDays)
    }

    private var fileURL: URL { directory.appendingPathComponent("meal-detections.json") }

    /// Appelé verrou pris.
    private func load() -> Persisted {
        if let persisted { return persisted }
        JournalWriter.shared.flush()
        var loaded = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(Persisted.self, from: $0) } ?? Persisted()
        if !(loaded.detections ?? []).isEmpty || !(loaded.meals ?? []).isEmpty || !(loaded.hypoAfter ?? []).isEmpty {
            let ok = migrateLegacy(loaded)
            if ok {
                loaded.detections = nil
                loaded.meals = nil
                loaded.hypoAfter = nil
            } else {
                blocked = true
            }
        }
        persisted = loaded
        return loaded
    }

    private static let sortedEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static func fingerprints<T: Encodable>(_ values: [T]) -> [String] {
        values.compactMap { try? Self.sortedEncoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }.sorted()
    }

    /// Ancien fichier unique → fichiers de jour. Copie `.ancien` d'abord ; le fichier n'est réécrit en petit qu'après
    /// une relecture égale ; sinon rien n'est changé et l'observation tourne en mémoire seulement.
    private func migrateLegacy(_ old: Persisted) -> Bool {
        let backup = fileURL.appendingPathExtension("ancien")
        if !FileManager.default.fileExists(atPath: backup.path) {
            guard (try? FileManager.default.copyItem(at: fileURL, to: backup)) != nil else { return false }
        }
        let detections = old.detections ?? [], meals = old.meals ?? [], hypos = (old.hypoAfter ?? []).sorted { $0.uuidString < $1.uuidString }
        func write<L: Codable>(_ journal: DailyJournal<L>, _ lines: [L], date: (L) -> Date) throws -> [Date] {
            var byDay: [String: (Date, [L])] = [:]
            for line in lines {
                byDay[DailyJournal<L>.dayName(of: date(line)), default: (date(line), [])].1.append(line)
            }
            for (_, day) in byDay { try journal.writeDay(day.0, lines: day.1) }
            return byDay.values.map { $0.0 }
        }
        var written: [() -> Void] = []
        do {
            let d = try write(detectionsJournal, detections) { $0.detectedAt }
            written += d.map { date in { try? FileManager.default.removeItem(at: self.detectionsJournal.fileURL(for: date)) } }
            let m = try write(mealsJournal, meals) { $0.date }
            written += m.map { date in { try? FileManager.default.removeItem(at: self.mealsJournal.fileURL(for: date)) } }
            // Les hypos n'ont pas de date : un seul fichier, au jour de la dernière détection (ou du jour).
            let hypoDay = detections.map(\.detectedAt).max() ?? Date()
            if !hypos.isEmpty {
                try hyposJournal.writeDay(hypoDay, lines: hypos.map(HypoLine.init))
                written.append { try? FileManager.default.removeItem(at: self.hyposJournal.fileURL(for: hypoDay)) }
            }
        } catch {
            written.forEach { $0() }
            return false
        }
        let same = Self.fingerprints(detectionsJournal.allLines()) == Self.fingerprints(detections)
            && Self.fingerprints(mealsJournal.allLines()) == Self.fingerprints(meals)
            && Set(hyposJournal.allLines().map(\.id)) == Set(hypos)
        guard same else {
            written.forEach { $0() }
            return false
        }
        // Fichier d'état réécrit en petit (écriture directe : c'est l'étape qui compte, pas la vitesse).
        var small = old
        small.detections = nil
        small.meals = nil
        small.hypoAfter = nil
        guard let data = try? JSONEncoder().encode(small), (try? data.write(to: fileURL, options: .atomic)) != nil else {
            written.forEach { $0() }
            return false
        }
        return true
    }

    // MARK: - Caches de la boucle (verrou pris)

    private func recentDetections() -> [UUID: MealDetection] {
        if let recent { return recent }
        var out: [UUID: MealDetection] = [:]
        for d in detectionsJournal.lastFiles(2) { out[d.id] = d }
        recent = out
        return out
    }

    private func meals() -> [EnteredMeal] {
        if let knownMeals { return knownMeals }
        let loaded = mealsJournal.allLines()
        knownMeals = loaded
        return loaded
    }

    private func hypos() -> Set<UUID> {
        if let knownHypos { return knownHypos }
        let loaded = Set(hyposJournal.allLines().map(\.id))
        knownHypos = loaded
        return loaded
    }

    /// Un pas d'observation. Renvoie les détections nouvelles ou mises à jour de chaque détecteur.
    @discardableResult
    public func step(_ input: MealDetectorInput) -> [String: [MealDetection]] {
        lock.withLock {
            var p = load()
            // Relecture, constat 07 : un calibrage lisible posé pendant que l'application tourne
            // remplace les paramètres en mémoire, comme après une relance. Un fichier absent ou illisible ne change rien.
            let read = MealCalibrationRead.read(from: directory.appendingPathComponent("meal-detector-settings.json"))
            var replaced = false
            if case .loaded(let fresh) = read, registry != nil, fresh.base != loadedSettings?.base { replaced = true }
            if registry == nil || replaced {
                let settings = read.settings
                let r = MealDetectorRegistry.standard(settings: settings)
                for d in r.detectors {
                    if let zipped = p.zippedStates?[d.id] {
                        d.importState((try? (zipped as NSData).decompressed(using: .zlib) as Data) ?? zipped)
                    } else if let data = p.states[d.id] {
                        d.importState(data)
                    }
                }
                loadedSettings = settings
                registry = r
                if replaced { reloadedAt = input.date }
            }
            guard let registry else { return [:] }
            let found = registry.step(input)
            var zipped = p.zippedStates ?? [:]
            for d in registry.detectors {
                guard let state = d.exportState() else { continue }
                zipped[d.id] = (try? (state as NSData).compressed(using: .zlib) as Data) ?? state
            }
            p.zippedStates = zipped
            p.states = [:]
            p.firstObservation = p.firstObservation ?? input.date
            guard !blocked else { persisted = p; return found }

            // Détections nouvelles ou changées : une ligne chacune.
            var known = recentDetections()
            for detection in found.values.flatMap({ $0 }) where known[detection.id] != detection {
                known[detection.id] = detection
                detectionsJournal.append(detection, now: input.date)
            }
            recent = known
            // Repas saisis pas encore vus.
            var seen = meals()
            for meal in input.meals where !seen.contains(where: { abs($0.date.timeIntervalSince(meal.date)) < 60 }) {
                seen.append(meal)
                mealsJournal.append(meal, now: input.date)
            }
            knownMeals = seen
            // Détections suivies d'une glycémie < 70 dans les 4 h.
            if let current = input.glucose.max(by: { $0.date < $1.date }), current.mgdl < 70 {
                var hypo = hypos()
                for d in known.values where current.date >= d.detectedAt && current.date <= d.detectedAt.addingTimeInterval(4 * 3600)
                    && !hypo.contains(d.id) {
                    hypo.insert(d.id)
                    hyposJournal.append(HypoLine(id: d.id), now: input.date)
                }
                knownHypos = hypo
            }
            purgeOncePerDay(now: input.date)
            persisted = p
            // État des détecteurs : petit, réécrit après coup par la file des journaux.
            if let data = try? JSONEncoder().encode(p) {
                JournalWriter.shared.replace(data, at: fileURL, journal: "meal-detector-state")
            }
            return found
        }
    }

    private func purgeOncePerDay(now: Date) {
        let day = DailyJournal<EnteredMeal>.dayName(of: now)
        guard day != lastPurgeDay else { return }
        lastPurgeDay = day
        detectionsJournal.purgeLater(now: now)
        mealsJournal.purgeLater(now: now)
        hyposJournal.purgeLater(now: now)
    }

    /// Détections gardées (de la plus ancienne à la plus récente) : lecture complète, à la demande.
    public var detections: [MealDetection] {
        lock.withLock {
            _ = load()
            var byID: [UUID: MealDetection] = [:]
            var order: [UUID] = []
            for d in detectionsJournal.allLines() {
                if byID[d.id] == nil { order.append(d.id) }
                byID[d.id] = d
            }
            return order.compactMap { byID[$0] }.sorted { $0.detectedAt < $1.detectedAt }
        }
    }
    public var firstObservation: Date? { lock.withLock { load().firstObservation } }

    /// Conditions de passage conseillées pour un détecteur, à partir de l'observation en production.
    public func readiness(for detector: String, now: Date = Date()) -> MealDetectorReadiness {
        let first = firstObservation
        let all = detections
        let (seenMeals, hypo) = lock.withLock { (meals(), hypos()) }
        var r = MealDetectorReadiness.make(detector: detector, detections: all, meals: seenMeals,
                                           glucose: [], firstObservation: first, now: now)
        r.hyposAfterDetection = all.filter { $0.detector == detector && hypo.contains($0.id) }.count
        return r
    }

    /// Le détecteur choisi a-t-il annoncé un repas dans les 10 dernières minutes (pour la décision, phase H) ? Lit
    /// seulement les détections récentes, gardées en mémoire.
    public func recentDetection(by detector: String, now: Date, within minutes: Double = 10) -> MealDetection? {
        lock.withLock {
            _ = load()
            return recentDetections().values
                .filter { $0.detector == detector && $0.detectedAt <= now && $0.detectedAt > now.addingTimeInterval(-minutes * 60) }
                .filter { $0.detectedAt >= reloadedAt ?? .distantPast }
                .max { $0.detectedAt < $1.detectedAt }
        }
    }

    /// Entrées d'un pas à partir de l'entrée du fantôme et du journal de l'insuline (doses réellement injectées).
    public static func input(from ghost: GhostInput, insulin: [InsulinLogEntry], proteinByMeal: [String: Double] = [:],
                             daySettings: AlgorithmSettings? = nil)
        -> MealDetectorInput {
        let since = ghost.date.addingTimeInterval(-6 * 3600)
        let doses = insulin.filter { $0.injected && $0.kind == .bolus && $0.date >= since && $0.date <= ghost.date }
            .compactMap { e in e.units.map { InsulinDose(date: e.date, units: $0) } }
        let meals = ghost.meals.map { EnteredMeal(date: $0.date, carbs: $0.carbs, protein: $0.id.flatMap { proteinByMeal[$0] } ?? 0,
                                                  moment: $0.moment) }
        let habits = MealHabits.habits(meals: ghost.meals, glucose: ghost.glucose, now: ghost.date, timeZone: ghost.timeZone)
        let peak = ghost.curves.entries.last?.curve.peakMinutes ?? 75
        var sample = MealDetectorInput(date: ghost.date, timeZone: ghost.timeZone, glucose: ghost.glucose, insulin: doses,
                                 meals: meals, habits: habits, usualCarbs: MealDetectorInput.medianCarbs(meals),
                                 therapy: ghost.therapy, insulinPeakMinutes: peak)
        if let daySettings {
            sample.daySchedule = GhostEngine.dayHabits(for: ghost, settings: daySettings)
        }
        return sample
    }
}
