import Foundation

/// Comparaison des prévisions (Autre › Prévision › Comparaison) : Gluciprote, v2, Trio et Loop, à +30, +60
/// et +120 min, contre les mesures du capteur une fois connues.
///
/// - Gluciprote, v2 et Trio sont recalculés toutes les 5 min sur l'historique du capteur et des repas : mêmes
///   calculs que l'écran au même instant (un repas saisi après coup avec une heure passée compte toutefois dès
///   cette heure-là).
/// - Loop ne peut pas être recalculé : sa prévision réelle (celle de son widget, `StatusExtensionContext`, lue dans
///   l'App Group partagé) est notée à chaque vérification des alertes (`LoopForecastLog`). Elle n'existe que sur
///   l'iPhone de test, où Loop tourne.
/// - Alertes : celles de chaque algorithme (Trio : la règle réglée sur le backtest, pour comparer seulement).
///   Vraie si le capteur passe sous 70 (hypo) ou au-dessus de 250 (hyper) dans les 3 h. Les alertes à moins de
///   30 min d'écart forment un seul épisode, comme dans le backtest.
enum ForecastComparison {
    enum Source: String, Codable, CaseIterable, Identifiable {
        case custom, v2, trio, loop, cusum
        var id: String { rawValue }
        var label: String {
            switch self {
            case .custom: "Gluciprote"
            case .v2: "v2"
            case .trio: "Trio"
            case .loop: "Loop"
            case .cusum: "CUSUM"
            }
        }
    }

    /// Une prévision notée : valeurs à +30, +60 et +120 min (mg/dL), alertes.
    struct Sample: Codable, Hashable {
        var source: Source
        /// Dernière mesure du capteur (Loop : début de sa courbe).
        var date: Date
        var start: Double
        var predicted: [Int: Double]
        var hypo: Bool
        var hyper: Bool
    }

    /// Horizons notés (min). +4 h et +6 h depuis le 16/11/2026 : Trio s'arrête à 4 h, v2 à 3 h.
    static let horizons = [30, 60, 120, 240, 360]
    /// Horizons communs à tous les algorithmes : le verdict du plus juste ne compare que ceux-là.
    static let commonHorizons = [30, 60, 120]
    static let step: TimeInterval = 300
    static let alertWindow: TimeInterval = 3 * 3600
    static let episodeGap: TimeInterval = 30 * 60

    /// Gluciprote, v2 et Trio toutes les 5 min de `start` à `end`, à partir des mesures et des repas.
    /// CUSUM (05/12/2026) : la prévision sur mesure telle qu'une boucle fermée SANS repas saisis la verrait, les
    /// glucides venant seulement des repas détectés par le détecteur Kalman + CUSUM de Loop (injectés dès leur
    /// détection) ; les bolus réels restent comptés. Absente sans détections (Gluciprote seule).
    static func samples(readings: [GlucoseReading], meals: [Meal], settings: Settings, from start: Date, to end: Date,
                        detectedMeals: [DetectedMealInfo] = []) -> [Sample] {
        let sensor = readings.filter(\.source.isSensor).sorted { $0.date < $1.date }
        let sortedMeals = meals.sorted { $0.date < $1.date }
        let mgdl = settings.glucoseUnit.fromMgdl
        var out: [Sample] = []
        var previousTrioLow = false, previousDate: Date?
        var t = start
        var low = 0, high = 0
        while t <= end {
            // Mesures des 14 dernières heures (oref regarde 6 h de glucides et l'insuline de la veille au soir).
            while low < sensor.count && sensor[low].date < t.addingTimeInterval(-14 * 3600) { low += 1 }
            while high < sensor.count && sensor[high].date <= t { high += 1 }
            let window = Array(sensor[low..<high])
            let mealWindow = sortedMeals.filter { $0.date <= t && $0.date >= t.addingTimeInterval(-24 * 3600) }
            if let last = window.last, t.timeIntervalSince(last.date) < 20 * 60 {
                let value = { (points: [GlucoseForecast.Point], h: Int) in points.first { Int(($0.date.timeIntervalSince(last.date) / 60).rounded()) == h }.map { $0.value / mgdl } }
                for algorithm in [ForecastAlgorithm.custom, .v2] {
                    if let f = GlucoseForecast.make(readings: window, meals: mealWindow, settings: settings, now: t, algorithm: algorithm) {
                        let kinds = f.alerts.map(\.kind)
                        var predicted = Dictionary(uniqueKeysWithValues: horizons.compactMap { h in value(f.points, h).map { (h, $0) } })
                        if algorithm == .custom {
                            // Gluciprote à +4 h et +6 h : sa courbe longue (la carte s'arrête à 3 h).
                            let t0 = last.date.timeIntervalSinceReferenceDate
                            let entries = CustomForecast.entries(mealWindow, start: t0, now: t.timeIntervalSinceReferenceDate)
                            let long = CustomForecast.predict(
                                start: t0, glucose: last.mgdl, meals: entries.meals, doses: entries.doses,
                                history: window.suffix(60).map { (date: $0.date.timeIntervalSinceReferenceDate, mgdl: $0.mgdl) },
                                curve: { settings.insulinCurve(at: Date(timeIntervalSinceReferenceDate: $0)) }, horizon: 360).points
                            for h in horizons where predicted[h] == nil && h / 5 < long.count { predicted[h] = long[h / 5] }
                        }
                        out.append(Sample(source: algorithm == .custom ? .custom : .v2, date: f.start, start: f.startValue / mgdl,
                                          predicted: predicted,
                                          hypo: kinds.contains(.hypo), hyper: kinds.contains(.hyper)))
                    }
                }
                if !detectedMeals.isEmpty {
                    let t0 = last.date.timeIntervalSinceReferenceDate
                    let unannounced = mealWindow.map { Meal(date: $0.date, items: [], glucose: nil, bolus: $0.bolus) }
                        + detectedMeals.filter { $0.detectedAt <= t && $0.start >= t.addingTimeInterval(-24 * 3600) }.map {
                            Meal(date: $0.start, items: [MealItem(foodName: "Repas détecté", quantity: $0.carbs, unit: "g",
                                                                  grams: $0.carbs, carbs: $0.carbs, protein: 0, salt: 0,
                                                                  portions: 1, potassiumRich: false)],
                                 glucose: nil, bolus: 0)
                        }
                    let entries = CustomForecast.entries(unannounced, start: t0, now: t.timeIntervalSinceReferenceDate)
                    let points = CustomForecast.predict(
                        start: t0, glucose: last.mgdl, meals: entries.meals, doses: entries.doses,
                        history: window.suffix(60).map { (date: $0.date.timeIntervalSinceReferenceDate, mgdl: $0.mgdl) },
                        curve: { settings.insulinCurve(at: Date(timeIntervalSinceReferenceDate: $0)) }, horizon: 360).points
                    let within = points.prefix(Int(alertWindow / step) + 1).dropFirst()
                    out.append(Sample(source: .cusum, date: last.date, start: last.mgdl / mgdl,
                                      predicted: Dictionary(uniqueKeysWithValues: horizons.filter { $0 / 5 < points.count }
                                          .map { ($0, points[$0 / 5] / mgdl) }),
                                      hypo: last.mgdl >= 70 && within.contains { $0 < 70 },
                                      hyper: within.contains { $0 > GlucoseForecast.hyperMgdl }))
                }
                // Trio : le calcul précédent (5 min avant) sert de second calcul pour le risque d'hypo.
                if let r = TrioForecast.run(sensor: window, meals: mealWindow, settings: settings, at: t) {
                    let lowNow = TrioForecast.isLowRisk(r)
                    let consecutive = previousDate.map { t.timeIntervalSince($0) <= 600 } ?? false
                    let curves = [r.iob, r.zt] + (r.showsCOB ? [r.cob] : []) + (r.showsUAM ? [r.uam] : [])
                    out.append(Sample(source: .trio, date: last.date, start: last.mgdl,
                                      predicted: Dictionary(uniqueKeysWithValues: horizons.filter { $0 / 5 < r.blend.count }.map { ($0, r.blend[$0 / 5]) }),
                                      hypo: lowNow && previousTrioLow && consecutive,
                                      hyper: curves.allSatisfy { $0[1...36].contains { $0 > GlucoseForecast.hyperMgdl } }))
                    previousTrioLow = lowNow
                    previousDate = t
                }
            }
            t = t.addingTimeInterval(step)
        }
        return out
    }

    struct Stats: Hashable {
        /// Erreur absolue moyenne (mg/dL) et nombre de prévisions mesurées, par horizon.
        var mae: [Int: Double] = [:]
        var count: [Int: Int] = [:]
        /// Épisodes d'alerte confirmés ou non par le capteur (en attente exclus).
        var hypoTrue = 0, hypoFalse = 0, hyperTrue = 0, hyperFalse = 0
        var samples = 0
    }

    /// Statistiques par algorithme pour les prévisions faites entre `start` et `end`.
    static func stats(_ samples: [Sample], readings: [GlucoseReading], from start: Date, to end: Date, now: Date) -> [Source: Stats] {
        let sensor = SensorReadings(readings)
        var result: [Source: Stats] = [:]
        for source in Source.allCases {
            let mine = samples.filter { $0.source == source && $0.date >= start && $0.date <= end }.sorted { $0.date < $1.date }
            guard !mine.isEmpty else { continue }
            var stats = Stats(samples: mine.count)
            for h in horizons {
                let errors = mine.compactMap { s -> Double? in
                    guard let p = s.predicted[h], let actual = sensor.nearest(to: s.date.addingTimeInterval(Double(h) * 60), within: 300) else { return nil }
                    return abs(actual.mgdl - p)
                }
                stats.count[h] = errors.count
                if !errors.isEmpty { stats.mae[h] = errors.reduce(0, +) / Double(errors.count) }
            }
            let hypo = episodes(mine.filter(\.hypo), sensor: sensor, now: now) { $0 < 70 }
            let hyper = episodes(mine.filter(\.hyper), sensor: sensor, now: now) { $0 > 250 }
            (stats.hypoTrue, stats.hypoFalse) = hypo
            (stats.hyperTrue, stats.hyperFalse) = hyper
            result[source] = stats
        }
        return result
    }

    /// Épisodes (alertes à moins de 30 min d'écart) vrais et faux ; un épisode encore indécis n'est pas compté.
    private static func episodes(_ alerts: [Sample], sensor: SensorReadings, now: Date, crosses: (Double) -> Bool) -> (Int, Int) {
        var groups: [[Sample]] = []
        for a in alerts {
            if let last = groups.last?.last, a.date.timeIntervalSince(last.date) <= episodeGap { groups[groups.count - 1].append(a) }
            else { groups.append([a]) }
        }
        var yes = 0, no = 0
        for group in groups {
            let confirmed = group.contains { s in
                sensor.between(s.date.addingTimeInterval(1), s.date.addingTimeInterval(alertWindow)).contains { crosses($0.mgdl) }
            }
            if confirmed { yes += 1 }
            else if let last = group.last, now.timeIntervalSince(last.date) >= alertWindow { no += 1 }
        }
        return (yes, no)
    }
}

/// Prévisions réelles de Loop, notées pour la comparaison. Loop écrit sa courbe dans l'App Group partagé
/// (`com.loopkit.Loop.StatusExtensionContext`, lu par son widget) ; Gluciprote la lit, sans rien écrire chez Loop.
enum LoopForecastLog {
    static let contextKey = "com.loopkit.Loop.StatusExtensionContext"
    /// Ancienne clé des réglages partagés : lue une dernière fois pour la migration, puis retirée.
    static let logKey = "forecastComparison.loop"
    /// Durée de conservation (v98, spec 3.1) : un an, en fichiers par jour.
    static let keptDays = 365.0
    /// Plage lue par défaut (jours).
    static let defaultReadDays = 8.0

    private static var defaults: UserDefaults? { defaultsOverride ?? UserDefaults(suiteName: AppGroup.identifier) }
    /// Pour les tests : réglages et dossier de remplacement.
    nonisolated(unsafe) static var defaultsOverride: UserDefaults?
    nonisolated(unsafe) static var directoryOverride: URL?

    /// `<App Group>/Library/Application Support/Glucoprot/loop-forecasts/` (aucune extension ne le lit).
    static var directory: URL? {
        if let directoryOverride { return directoryOverride }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier)?
            .appendingPathComponent("Library/Application Support/Glucoprot/loop-forecasts", isDirectory: true)
    }

    private static func fileName(for date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d.jsonl", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func readFile(_ url: URL) -> [ForecastComparison.Sample] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        // Une ligne illisible (écriture interrompue) n'efface que cette ligne.
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(ForecastComparison.Sample.self, from: Data($0)) }
    }

    /// Ajoute des lignes à la fin du fichier du jour, sans le relire ni le réécrire.
    private static func append(_ samples: [ForecastComparison.Sample], to url: URL) -> Bool {
        let encoder = JSONEncoder()
        var blob = Data()
        for sample in samples {
            guard let line = try? encoder.encode(sample) else { return false }
            blob.append(line); blob.append(UInt8(ascii: "\n"))
        }
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !manager.fileExists(atPath: url.path) { guard manager.createFile(atPath: url.path, contents: nil) else { return false } }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: blob)
            return true
        } catch { return false }
    }

    /// Migration : l'ancienne clé est recopiée dans les fichiers par jour, relue et comptée, et seulement alors retirée.
    /// En cas d'échec, la clé reste intacte et la migration sera retentée.
    @discardableResult
    static func migrateFromDefaults() -> Bool {
        guard let defaults, let data = defaults.data(forKey: logKey) else { return true }
        guard let old = try? JSONDecoder().decode([ForecastComparison.Sample].self, from: data), let directory else { return false }
        var byDay: [String: [ForecastComparison.Sample]] = [:]
        for sample in old { byDay[fileName(for: sample.date), default: []].append(sample) }
        for (name, samples) in byDay {
            let url = directory.appendingPathComponent(name)
            let present = Set(readFile(url).map { $0.date })
            let missing = samples.filter { !present.contains($0.date) }
            if !missing.isEmpty, !append(missing, to: url) { return false }
        }
        // Vérification : chaque échantillon de l'ancienne clé se retrouve dans les fichiers.
        for (name, samples) in byDay {
            let present = Set(readFile(directory.appendingPathComponent(name)).map { $0.date })
            guard samples.allSatisfy({ present.contains($0.date) }) else { return false }
        }
        defaults.removeObject(forKey: logKey)
        return true
    }

    /// Courbe complète calculée par Loop lui-même (environ 4 h), en mg/dL ; nil si Loop ne tourne pas sur cet
    /// iPhone (ou n'a pas encore calculé).
    static func curve(from context: [String: Any]? = defaults?.dictionary(forKey: contextKey))
        -> (start: Date, interval: TimeInterval, mgdl: [Double])? {
        guard let predicted = context?["predictedGlucose"] as? [String: Any],
              let values = predicted["values"] as? [Double], !values.isEmpty,
              let startDate = predicted["startDate"] as? Date,
              let interval = predicted["interval"] as? TimeInterval, interval > 0 else { return nil }
        let unit = predicted["unit"] as? String ?? "mg/dL"
        let factor = unit.contains("mmol") ? 18.0156 : 1
        return (startDate, interval, values.map { $0 * factor })
    }

    /// Prévision actuelle de Loop, nil si Loop ne tourne pas sur cet iPhone (ou n'a pas encore calculé).
    static func current(from context: [String: Any]? = defaults?.dictionary(forKey: contextKey)) -> ForecastComparison.Sample? {
        guard let (startDate, interval, mgdl) = curve(from: context), let first = mgdl.first else { return nil }
        let value = { (minutes: Double) -> Double? in
            let x = minutes * 60 / interval
            let i = Int(x.rounded(.down))
            guard i + 1 < mgdl.count else { return i < mgdl.count && x == Double(i) ? mgdl[i] : nil }
            return mgdl[i] + (mgdl[i + 1] - mgdl[i]) * (x - Double(i))
        }
        let within = mgdl.prefix(Int(ForecastComparison.alertWindow / interval) + 1).dropFirst()
        return ForecastComparison.Sample(
            source: .loop, date: startDate, start: first,
            predicted: Dictionary(uniqueKeysWithValues: ForecastComparison.horizons.compactMap { h in value(Double(h)).map { (h, $0) } }),
            hypo: first >= 70 && within.contains { $0 < 70 },
            hyper: within.contains { $0 > 250 })
    }

    /// Prévisions notées des 8 derniers jours.
    static var samples: [ForecastComparison.Sample] { samples() }

    /// Prévisions notées entre `from` (par défaut 8 jours avant `to`) et `to` (par défaut maintenant), les plus anciennes d'abord.
    static func samples(from: Date? = nil, to: Date = .now) -> [ForecastComparison.Sample] {
        migrateFromDefaults()
        guard let directory else { return [] }
        let start = from ?? to.addingTimeInterval(-defaultReadDays * 86400)
        let calendar = Calendar.current
        var out: [ForecastComparison.Sample] = []
        var day = calendar.startOfDay(for: start)
        while day <= to {
            out += readFile(directory.appendingPathComponent(fileName(for: day))).filter { $0.date >= start && $0.date <= to }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return out.sorted { $0.date < $1.date }
    }

    /// Note la prévision actuelle de Loop (une seule fois par courbe) en ajoutant une ligne au fichier du jour,
    /// et supprime les fichiers de plus d'un an.
    @discardableResult
    static func record(now: Date = .now, context: [String: Any]? = defaults?.dictionary(forKey: contextKey)) -> Bool {
        guard let sample = current(from: context) else { return false }
        migrateFromDefaults()
        guard let directory else { return false }
        let url = directory.appendingPathComponent(fileName(for: sample.date))
        guard !readFile(url).contains(where: { $0.date == sample.date }) else { return true }
        _ = append([sample], to: url)
        prune(now: now, in: directory)
        return true
    }

    /// Supprime les fichiers dont le jour entier est plus vieux que la durée de conservation.
    private static func prune(now: Date, in directory: URL) {
        let manager = FileManager.default
        let cutoff = fileName(for: now.addingTimeInterval(-keptDays * 86400))
        for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".jsonl") && name < cutoff {
            try? manager.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// Loop tourne sur cet iPhone (sa prévision est lisible).
    static var isAvailable: Bool { current() != nil }
}
