import Foundation

// Durée des boucles (v98, tâche 6) : chaque boucle laisse un enregistrement (durée totale, temps passé dans chaque
// journal). Une boucle de plus de 10 s déclenche une alerte, au plus une par heure ; la nuit (0 h à 6 h), elle va au
// mur seulement et la notification attend 6 h.

public struct LoopTimingRecord: Codable, Equatable, Sendable {
    public var date: Date
    public var loopSeconds: TimeInterval
    public var journalSeconds: [String: TimeInterval]
    /// v99 : empreinte mémoire `phys_footprint` (octets) et temps processeur cumulé du processus (secondes), nil si illisibles.
    public var memoryFootprintBytes: UInt64?
    public var cpuSeconds: Double?
    /// v99 (point 54) : octets écrits par les journaux depuis minuit (ce lancement de l'app), nil si inconnu.
    public var bytesWrittenToday: Int?

    public init(date: Date, loopSeconds: TimeInterval, journalSeconds: [String: TimeInterval] = [:],
                memoryFootprintBytes: UInt64? = nil, cpuSeconds: Double? = nil, bytesWrittenToday: Int? = nil) {
        self.bytesWrittenToday = bytesWrittenToday
        self.date = date
        self.loopSeconds = loopSeconds
        self.journalSeconds = journalSeconds
        self.memoryFootprintBytes = memoryFootprintBytes
        self.cpuSeconds = cpuSeconds
    }
}

public final class LoopTiming: @unchecked Sendable {
    public static let alertSeconds: TimeInterval = 10
    public static let minimumGap: TimeInterval = 3600
    static let keptDays = 7.0

    public static let shared = LoopTiming(fileURL: GhostJournal.journalURL.deletingLastPathComponent()
        .appendingPathComponent("loop-timing.jsonl"), timeZone: .current)

    private let fileURL: URL?
    private let timeZone: TimeZone
    private let writer: JournalWriter
    private let lock = NSLock()
    private var records: [LoopTimingRecord] = []
    private var lastAlert: Date?
    private var pendingNight: LoopTimingRecord?

    /// `fileURL` nil : en mémoire seulement (tests). Relit les 7 derniers jours ; ce qui est plus ancien est écarté à
    /// la relecture (au lancement, jamais dans une boucle).
    public init(fileURL: URL?, timeZone: TimeZone = .current, writer: JournalWriter = .shared, now: Date = Date()) {
        self.fileURL = fileURL
        self.timeZone = timeZone
        self.writer = writer
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        let limit = now.addingTimeInterval(-Self.keptDays * 86400)
        var all = 0
        for line in data.split(separator: 0x0A) {
            all += 1
            if let record = try? decoder.decode(LoopTimingRecord.self, from: Data(line)), record.date >= limit {
                records.append(record)
            }
        }
        if records.count < all {
            let encoder = JSONEncoder()
            let text = records.compactMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
            try? (text.joined(separator: "\n") + (text.isEmpty ? "" : "\n")).write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    /// Note une boucle (en mémoire, puis écrite par la file des journaux : l'appelant ne bloque pas).
    public func record(_ record: LoopTimingRecord) {
        lock.withLock {
            records.append(record)
            let limit = record.date.addingTimeInterval(-Self.keptDays * 86400)
            if let first = records.first, first.date < limit { records.removeAll { $0.date < limit } }
        }
        if let fileURL, let data = try? JSONEncoder().encode(record) {
            writer.append(data, to: fileURL, journal: "loop-timing")
        }
    }

    /// « La boucle a pris 14 s, dont 9 s pour les journaux. »
    public static func text(for record: LoopTimingRecord) -> String {
        let journals = record.journalSeconds.values.reduce(0, +)
        return "La boucle a pris \(Int(record.loopSeconds.rounded())) s, dont \(Int(journals.rounded())) s pour les journaux."
    }

    /// Boucle plus longue que le seuil ? (texte pour le mur, sans limite de fréquence)
    public func wallText(for record: LoopTimingRecord) -> String? {
        record.loopSeconds > Self.alertSeconds ? Self.text(for: record) : nil
    }

    /// Texte de la notification à envoyer maintenant, ou nil : boucle rapide, notification déjà envoyée il y a moins
    /// d'une heure, ou nuit (la notification attend 6 h : elle sort à la première boucle après 6 h).
    public func alert(for record: LoopTimingRecord, now: Date) -> String? {
        lock.withLock {
            let night = NightWindow.contains(now, timeZone: timeZone)
            var candidate: LoopTimingRecord?
            if record.loopSeconds > Self.alertSeconds { candidate = record }
            if night {
                if let candidate { pendingNight = candidate }
                return nil
            }
            if let pending = pendingNight {
                candidate = pending
            }
            guard let candidate else { return nil }
            if let lastAlert, now.timeIntervalSince(lastAlert) < Self.minimumGap { return nil }
            lastAlert = now
            pendingNight = nil
            return Self.text(for: candidate)
        }
    }

    /// Médiane et maximum des durées de boucle sur `days` jours (0 sans mesure).
    public func summary(days: Int, now: Date) -> (median: TimeInterval, max: TimeInterval) {
        let limit = now.addingTimeInterval(-Double(days) * 86400)
        let values = lock.withLock { records.filter { $0.date >= limit && $0.date <= now }.map(\.loopSeconds) }.sorted()
        guard !values.isEmpty else { return (0, 0) }
        let mid = values.count / 2
        let median = values.count % 2 == 1 ? values[mid] : (values[mid - 1] + values[mid]) / 2
        return (median, values[values.count - 1])
    }
}

/// Octets écrits par les journaux, par jour local (point 54 : voir d'un coup d'oeil ce qui use la mémoire flash).
/// En mémoire, borné à `keptDays` jours ; repart de zéro à chaque lancement de l'app.
public final class DailyBytes: @unchecked Sendable {
    public static let shared = DailyBytes()
    static let keptDays = 14

    private let lock = NSLock()
    private var days: [String: Int] = [:]
    private let calendar: Calendar

    public init(calendar: Calendar = .current) { self.calendar = calendar }

    private func key(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public func add(_ bytes: Int, on date: Date) {
        guard bytes > 0 else { return }
        lock.withLock {
            days[key(date), default: 0] += bytes
            if days.count > Self.keptDays {
                for old in days.keys.sorted().prefix(days.count - Self.keptDays) { days[old] = nil }
            }
        }
    }

    public func total(on date: Date) -> Int { lock.withLock { days[key(date)] ?? 0 } }
    var dayCount: Int { lock.withLock { days.count } }
}

/// Rechargement du widget (point 54) : au plus un par `minimumGap`. Une demande refusée n'est pas perdue : un seul
/// rechargement différé part à la fin de l'intervalle, avec les données les plus récentes. Les rechargements
/// partaient à chaque boucle, à chaque retour au premier plan et à chaque rafraîchissement de l'écran.
public final class WidgetReloadGate: @unchecked Sendable {
    public static let shared = WidgetReloadGate()
    public static let minimumGap: TimeInterval = 120

    public enum Decision: Equatable, Sendable {
        case now
        /// Un rechargement partira dans ce délai (une seule demande en attente à la fois).
        case later(TimeInterval)
        /// Un rechargement différé est déjà prévu : rien à faire.
        case covered
    }

    private let lock = NSLock()
    private let gap: TimeInterval
    private var last: Date?
    private var pending = false

    public init(gap: TimeInterval = WidgetReloadGate.minimumGap) { self.gap = gap }

    public func request(now: Date) -> Decision {
        lock.withLock {
            guard let last, now.timeIntervalSince(last) < gap else {
                last = now
                pending = false
                return .now
            }
            if pending { return .covered }
            pending = true
            return .later(gap - now.timeIntervalSince(last))
        }
    }

    /// À appeler quand le rechargement différé part.
    public func fired(now: Date) {
        lock.withLock { last = now; pending = false }
    }

    /// Demande un rechargement : `reload` part tout de suite ou une fois, après le délai. Fil principal attendu.
    public func reload(now: Date = Date(), _ reload: @escaping @Sendable () -> Void) {
        switch request(now: now) {
        case .now: reload()
        case .covered: break
        case .later(let delay):
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
                fired(now: Date())
                reload()
            }
        }
    }
}
