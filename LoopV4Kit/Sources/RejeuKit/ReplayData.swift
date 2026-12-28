// RejeuKit : lecture des relevés (Mac seulement). Les fichiers lus contiennent des données de santé : ils restent
// dans le dossier de mesure, hors de Git. Rien ici n'écrit ailleurs que dans le dossier de sortie donné.
import Foundation
import LoopV4Kit

/// Dose réellement envoyée par Loop de lui-même.
public struct RealDose: Equatable, Sendable {
    public var date: Date
    public var units: Double
    public init(date: Date, units: Double) { self.date = date; self.units = units }
}

/// Une ligne du journal des actions (`actions-AAAA-MM-JJ.jsonl`) : seulement ce que le rejeu en lit.
public struct ActionLine: Decodable, Equatable, Sendable {
    public var date: Date
    public var kind: String
    public var mode: String?
    public var simulated: Bool?
    public var units: Double?
    public var glucose: Double?
    public var reason: String?
    public var automatic: Bool?
    public var path: String?

    public init(date: Date, kind: String, mode: String? = "fermee", simulated: Bool? = false, units: Double? = nil,
                glucose: Double? = nil, reason: String? = nil, automatic: Bool? = nil, path: String? = nil) {
        self.date = date; self.kind = kind; self.mode = mode; self.simulated = simulated; self.units = units
        self.glucose = glucose; self.reason = reason; self.automatic = automatic; self.path = path
    }
}

/// Vraies doses automatiques d'une fenêtre, et ce qui les établit.
public struct RealDoses: Equatable, Sendable {
    /// Corrections automatiques : notées « envoyées » au journal des actions ET présentes au journal d'insuline.
    public var corrections: [RealDose] = []
    /// Parts de repas automatiques (hors restes décidés par l'utilisateur).
    public var mealParts: [RealDose] = []
    /// Corrections du journal des actions sans bolus correspondant au journal d'insuline (écartées de la vérité).
    public var correctionsWithoutBolus = 0
    /// Bolus automatiques du journal d'insuline dans la fenêtre (corrections, parts et restes de repas).
    public var automaticBolusCount = 0
    public var automaticBolusUnits = 0.0
    /// Lignes « corrigée d'après la pompe » ignorées (défaut corrigé dans la R11 : le bolus d'origine est gardé).
    public var ignoredPumpCorrections = 0
}

public enum ReplayData {
    /// Jours `AAAA-MM-JJ` de `from` à `to` inclus.
    public static func days(from: String, to: String) -> Set<String> {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let a = f.date(from: from), let b = f.date(from: to), a <= b else { return [] }
        var result = Set<String>()
        var d = a
        while d <= b { result.insert(f.string(from: d)); d = d.addingTimeInterval(86_400) }
        return result
    }

    /// Jour local (fuseau de Paris, celui des relevés) d'une date.
    public static func day(_ date: Date, timeZone: TimeZone = TimeZone(identifier: "Europe/Paris")!) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// Boucles d'un dossier de relevés (`boucles/` et `repas/`) sur une fenêtre de jours. Le magasin lit un dossier
    /// plat : des liens symboliques sont posés dans `scratch` (sous le dossier de mesure). Le chargeur de
    /// l'application (`GhostInputStore`) reconstitue les lignes `"delta": true`.
    public static func loadInputs(dataDirectory: URL, days: Set<String>, scratch: URL) throws
        -> (inputs: [GhostInput], unreadableDays: [String]) {
        let fm = FileManager.default
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        for sub in ["boucles", "repas"] {
            let dir = dataDirectory.appendingPathComponent(sub)
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where days.contains(where: { name.contains($0) }) {
                let link = scratch.appendingPathComponent(name)
                if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil { try fm.removeItem(at: link) }
                try fm.createSymbolicLink(at: link, withDestinationURL: dir.appendingPathComponent(name))
            }
        }
        let loaded = GhostInputStore(directory: scratch).load(days: days)
        return (loaded.inputs.sorted { $0.date < $1.date }, loaded.unreadableDays)
    }

    /// Réglages de l'algorithme en vigueur (`reglages/algorithm-settings.json`, clé `current`) ; absents : ceux d'origine.
    public static func settings(dataDirectory: URL) -> AlgorithmSettings {
        struct Wrapper: Decodable { var current: AlgorithmSettings }
        let file = dataDirectory.appendingPathComponent("reglages/algorithm-settings.json")
        guard let data = try? Data(contentsOf: file), let wrapper = try? JSONDecoder().decode(Wrapper.self, from: data) else {
            return .default
        }
        return wrapper.current
    }

    /// Adoptions datées des réglages (`reglages/algorithm-settings.json`, clé `history`) : seules les corrections
    /// acceptées comptent, dans l'ordre du temps.
    public static func settingsHistory(dataDirectory: URL) -> [SettingsAdoption] {
        struct Entry: Decodable { var date: Date; var accepted: Bool?; var settings: AlgorithmSettings? }
        struct Wrapper: Decodable { var history: [Entry]? }
        let file = dataDirectory.appendingPathComponent("reglages/algorithm-settings.json")
        guard let data = try? Data(contentsOf: file), let wrapper = try? JSONDecoder().decode(Wrapper.self, from: data) else {
            return []
        }
        return (wrapper.history ?? []).compactMap { entry -> SettingsAdoption? in
            guard entry.accepted != false, let settings = entry.settings else { return nil }
            return SettingsAdoption(date: entry.date, settings: settings)
        }.sorted { $0.date < $1.date }
    }

    /// Annonces « Je mange » enregistrées (première dose connue) : `reglages/announced-meals.json`.
    public static func announcements(dataDirectory: URL) -> [Date] {
        let file = dataDirectory.appendingPathComponent("reglages/announced-meals.json")
        guard let data = try? Data(contentsOf: file),
              let entries = try? JSONDecoder().decode([AnnouncedMealEntry].self, from: data) else { return [] }
        return entries.filter { $0.sentFirst != nil }.map(\.date).sorted()
    }

    /// Vrai si `url` est dans un dépôt Git (un dossier `.git` chez lui ou plus haut) : aucun relevé ne s'y écrit.
    public static func isInsideGitWorkTree(_ url: URL) -> Bool {
        var dir = url.standardizedFileURL
        while dir.path != "/" && !dir.path.isEmpty {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) { return true }
            dir = dir.deletingLastPathComponent()
        }
        return false
    }

    private static func lines(in directory: URL, prefix: String) -> [(file: String, line: Substring)] {
        let fm = FileManager.default
        var result: [(String, Substring)] = []
        for name in ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
        where name.hasPrefix(prefix) && name.hasSuffix(".jsonl") {
            guard let text = try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") where !line.isEmpty { result.append((name, line)) }
        }
        return result
    }

    /// Journal d'insuline consolidé : fichiers par jour, une opération par ligne, la DERNIÈRE ligne d'un identifiant
    /// fait foi (un identifiant peut revenir dans plusieurs fichiers de jour). Tous les fichiers du dossier sont lus.
    public static func insulinLog(directory: URL) -> [InsulinLogEntry] {
        struct Line: Decodable { var op: String; var entry: InsulinLogEntry }
        var latest: [String: InsulinLogEntry] = [:]
        let decoder = JSONDecoder()
        for (_, line) in lines(in: directory, prefix: "insulin-") {
            guard let decoded = try? decoder.decode(Line.self, from: Data(line.utf8)) else { continue }
            latest[decoded.entry.id] = decoded.entry
        }
        return latest.values.sorted { $0.date < $1.date }
    }

    /// Journal des actions des jours demandés, dans l'ordre du temps.
    public static func actions(directory: URL, days: Set<String>) -> [ActionLine] {
        let decoder = JSONDecoder()
        return lines(in: directory, prefix: "actions-")
            .filter { item in days.contains(where: { item.file.contains($0) }) }
            .compactMap { try? decoder.decode(ActionLine.self, from: Data($0.line.utf8)) }
            .sorted { $0.date < $1.date }
    }

    static let partText = "part du repas automatique"
    static let enteredText = "repas saisi dans Gluciprote"

    /// Vraies doses automatiques : une correction compte si le journal des actions la note « envoyée » par la boucle
    /// (`bolusValidated`, `automatic`) et si le journal d'insuline porte le bolus automatique correspondant (même
    /// dose, à 3 min près), ni retiré de Loop ni envoyé au simulateur. Les lignes « corrigée d'après la pompe » ne
    /// retirent rien (six retraits à tort avant la R11) : seul le bolus d'origine fait foi.
    public static func realDoses(actions: [ActionLine], insulin: [InsulinLogEntry], days: Set<String>) -> RealDoses {
        var result = RealDoses()
        let inWindow = insulin.filter { days.contains(day($0.date)) }
        let automatic = inWindow.filter { $0.kind == .bolus && $0.automatic && !$0.declared && $0.injected }
        result.automaticBolusCount = automatic.count
        result.automaticBolusUnits = automatic.reduce(0) { $0 + ($1.units ?? 0) }
        result.ignoredPumpCorrections = inWindow.filter { $0.kind == .pumpCorrection }.count
        var free = automatic
        for action in actions where action.kind == "bolusValidated" && action.simulated != true {
            guard let units = action.units, units.isFinite, units > 0 else { continue }
            let reason = action.reason ?? ""
            if action.automatic == true {
                if let index = free.firstIndex(where: { abs($0.date.timeIntervalSince(action.date)) <= 180
                                                        && abs(($0.units ?? -1) - units) < 0.001 }) {
                    free.remove(at: index)
                    result.corrections.append(RealDose(date: action.date, units: units))
                } else {
                    result.correctionsWithoutBolus += 1
                }
            } else if reason.contains(partText), action.path != "enteredMeal" {
                result.mealParts.append(RealDose(date: action.date, units: units))
            }
        }
        return result
    }

    /// Gestes de l'utilisateur lus dans le journal des actions (voir `ReplayEvent`).
    public static func events(actions: [ActionLine]) -> [ReplayEvent] {
        var events: [ReplayEvent] = []
        for action in actions where action.simulated != true {
            let reason = action.reason ?? ""
            switch action.kind {
            case "mealProposed":
                if reason.hasPrefix("Je mange : "), reason.contains("suite à la montée"), let total = action.units {
                    let hours = number(in: reason, after: "pendant ", before: " h") ?? AutoMealDosing.window / 3600
                    events.append(.announcedMeal(.init(
                        date: action.date, type: announcedType(reason), estimatedUnits: total, baselineGlucose: action.glucose,
                        sentFirst: number(in: reason, after: ", ", before: " U par l'écran Bolus") ?? 0,
                        alreadySent: number(in: reason, after: ", ", before: " U déjà envoyés par le repas automatique") ?? 0,
                        window: hours * 3600)))
                }
            case "mealStopped":
                if reason.contains(AutoMealDosing.EndReason.userStopped.label) { events.append(.userStopped(date: action.date)) }
            case "bolusValidated":
                guard action.automatic != true, let units = action.units else { break }
                if reason.contains(partText) {
                    // Part d'un épisode : automatique (le rejeu la calcule) sauf le reste décidé par l'utilisateur.
                    if action.path == "enteredMeal" { events.append(.userDose(date: action.date, units: units, inEpisode: true)) }
                } else {
                    // Repas saisi, proposition validée à la main : dose de l'utilisateur.
                    events.append(.userDose(date: action.date, units: units, inEpisode: false))
                }
            case "bolusRefused", "bolusExpired":
                events.append(.closedProposal(date: action.date))
            case "snackQuestion":
                events.append(.snackAsked(date: action.date))
            default: break
            }
        }
        return events.sorted { $0.date < $1.date }
    }

    static func announcedType(_ reason: String) -> AnnouncedMealType? {
        let text = reason.dropFirst("Je mange : ".count).lowercased()
        return AnnouncedMealType.allCases.first { text.hasPrefix($0.label.lowercased()) }
    }

    /// Nombre français (« 1,5 ») placé juste avant la DERNIÈRE occurrence de `before`, après la dernière occurrence de
    /// `after` qui le précède (« repas habituel » contient déjà « h » bien avant « pendant 2 h »).
    static func number(in text: String, after: String, before: String) -> Double? {
        guard let end = text.range(of: before, options: .backwards) else { return nil }
        let head = text[..<end.lowerBound]
        guard let start = head.range(of: after, options: .backwards) else { return nil }
        let raw = head[start.upperBound...].replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "\u{202F}", with: "").replacingOccurrences(of: " ", with: "")
        return Double(raw)
    }
}

/// Fidélité du rejeu face aux envois réels.
public struct Fidelity: Equatable, Sendable {
    public var realCount = 0, calculatedCount = 0, found = 0, extra = 0
    public var realUnits = 0.0, calculatedUnits = 0.0
    public var foundPercent: Double { realCount == 0 ? 100 : 100 * Double(found) / Double(realCount) }
    public var extraPercent: Double { realCount == 0 ? (extra == 0 ? 0 : 100) : 100 * Double(extra) / Double(realCount) }
    /// Seuils de l'utilisateur : au moins 95 % des doses réelles retrouvées, au plus 5 % de doses calculées en trop.
    public var reached: Bool { realCount > 0 && foundPercent >= 95 && extraPercent <= 5 }

    /// Une dose calculée retrouve une dose réelle si elle part à 150 s près (une boucle dure 5 min, l'envoi réel suit
    /// la boucle de quelques secondes) avec la même dose à un pas de pompe près (0,05 U).
    public static let dateTolerance: TimeInterval = 150
    public static let unitsTolerance = 0.051

    /// Appariement un à un, dans l'ordre du temps : même envoi à `dateTolerance` près et même dose à
    /// `unitsTolerance` près (un pas de pompe). Une dose calculée ne sert qu'une fois.
    public static func compare(real: [RealDose], calculated: [ReplayDose], dateTolerance: TimeInterval = Fidelity.dateTolerance,
                               unitsTolerance: Double = Fidelity.unitsTolerance)
        -> (Fidelity, unmatchedReal: [RealDose], unmatchedCalculated: [ReplayDose]) {
        var free = calculated.sorted { $0.date < $1.date }
        var missing: [RealDose] = []
        var f = Fidelity()
        f.realCount = real.count; f.calculatedCount = calculated.count
        f.realUnits = real.reduce(0) { $0 + $1.units }; f.calculatedUnits = calculated.reduce(0) { $0 + $1.units }
        for r in real.sorted(by: { $0.date < $1.date }) {
            let candidates = free.indices.filter { abs(free[$0].date.timeIntervalSince(r.date)) <= dateTolerance
                                                   && abs(free[$0].units - r.units) <= unitsTolerance }
            if let best = candidates.min(by: { abs(free[$0].date.timeIntervalSince(r.date)) < abs(free[$1].date.timeIntervalSince(r.date)) }) {
                free.remove(at: best); f.found += 1
            } else { missing.append(r) }
        }
        f.extra = free.count
        return (f, missing, free)
    }
}
