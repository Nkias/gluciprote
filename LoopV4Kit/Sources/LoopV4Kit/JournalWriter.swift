import Foundation

// File d'écriture des journaux (v98, tâche 6). Une écriture de journal ne retarde jamais une dose ni une décision de
// la boucle : `append` met la ligne en file et rend la main tout de suite ; une file série de priorité utilitaire
// écrit dans l'ordre. Les lectures qui doivent voir les écritures en attente appellent `flush()`.

public final class JournalWriter: @unchecked Sendable {
    public static let shared = JournalWriter()

    /// Octets lus et écrits par les journaux (mesure du budget d'une boucle, tests).
    public static let bytesWritten = Counter()
    public static let bytesRead = Counter()

    public final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        public var total: Int { lock.withLock { value } }
        public func add(_ n: Int) { lock.withLock { value += n } }
        public func reset() { lock.withLock { value = 0 } }
    }

    /// Nombre maximal de mesures de durée gardées en mémoire (quelques heures de boucles).
    static let maxSeconds = 2_000

    private let queue = DispatchQueue(label: "loopv4.journal-writer", qos: .utility)
    private let sink: (Data, URL) -> Void
    private let lock = NSLock()
    private var seconds: [(date: Date, journal: String, seconds: TimeInterval)] = []

    /// `sink` : l'écriture elle-même (remplaçable dans les tests, pour simuler un disque bloqué).
    public init(sink: @escaping (Data, URL) -> Void = JournalWriter.appendToFile) {
        self.sink = sink
    }

    /// Met `line` (une ligne, sans saut de ligne final) en file pour `url`. Ne bloque jamais l'appelant.
    public func append(_ line: Data, to url: URL, journal: String) {
        queue.async { [self] in
            let start = Date()
            sink(line, url)
            let elapsed = Date().timeIntervalSince(start)
            lock.withLock {
                seconds.append((date: start, journal: journal, seconds: elapsed))
                // Borné : quelques heures de boucles suffisent.
                if seconds.count > Self.maxSeconds { seconds.removeFirst(seconds.count - Self.maxSeconds) }
            }
        }
    }

    /// Fait passer `work` par la même file que les écritures (après celles déjà en file) : un nettoyage ne se croise
    /// jamais avec un ajout, et l'appelant ne bloque pas.
    public func perform(_ work: @escaping () -> Void) {
        queue.async(execute: work)
    }

    /// Attend que les écritures déjà en file soient faites (lectures, export, tests).
    public func flush() {
        queue.sync {}
    }

    /// Temps d'écriture cumulé par journal depuis `since`.
    public func writeSeconds(since: Date) -> [String: TimeInterval] {
        lock.withLock {
            var out: [String: TimeInterval] = [:]
            for item in seconds where item.date >= since { out[item.journal, default: 0] += item.seconds }
            return out
        }
    }

    /// Dernière écriture en échec (nil : la dernière a réussi). Les écritures étant faites après coup, c'est ici que
    /// l'on apprend qu'un disque plein ou un fichier protégé en a perdu une.
    public static var lastWriteError: String? { errorLock.withLock { lastError } }
    private static let errorLock = NSLock()
    nonisolated(unsafe) private static var lastError: String?
    private static func note(_ error: String?) { errorLock.withLock { lastError = error } }

    /// Remplace le contenu de `url` (fichier d'état, réécrit en entier, petit), hors du chemin de la boucle.
    public func replace(_ data: Data, at url: URL, journal: String) {
        queue.async { [self] in
            let start = Date()
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                Self.bytesWritten.add(data.count)
                DailyBytes.shared.add(data.count, on: Date())
                Self.note(nil)
            } catch {
                Self.note("\(url.lastPathComponent) : \(error)")
            }
            let elapsed = Date().timeIntervalSince(start)
            lock.withLock {
                seconds.append((date: start, journal: journal, seconds: elapsed))
                if seconds.count > Self.maxSeconds { seconds.removeFirst(seconds.count - Self.maxSeconds) }
            }
        }
    }

    /// Ajoute la ligne et un saut de ligne à la fin du fichier (créé avec son dossier au besoin). Si le fichier ne
    /// finit pas par un saut de ligne (écriture coupée), un saut de ligne est ajouté d'abord : la ligne abîmée ne
    /// contamine pas la suivante.
    public static func appendToFile(_ line: Data, _ url: URL) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            var data = Data()
            if size > 0 {
                try handle.seek(toOffset: size - 1)
                if let last = try handle.read(upToCount: 1), last.first != 0x0A { data.append(0x0A) }
                try handle.seekToEnd()
            }
            data.append(line)
            data.append(0x0A)
            try handle.write(contentsOf: data)
            bytesWritten.add(data.count)
            DailyBytes.shared.add(data.count, on: Date())
            note(nil)
        } catch {
            note("\(url.lastPathComponent) : \(error)")
        }
    }
}
