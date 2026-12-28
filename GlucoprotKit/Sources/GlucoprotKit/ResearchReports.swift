import Foundation

// Vue « Recherche » (V106, lot J). Les rapports de recherche sont calculés sur le Mac, sur une copie des données,
// puis copiés ici à la main pour être lus sur l'iPhone. Lecture seule : rien dans ce fichier ne lit ni ne modifie
// le traitement, les réglages ou la pompe, et rien ne sort de l'iPhone.

/// En-tête facultatif d'un rapport texte : un bloc entre deux lignes « --- » en tête de fichier, une information
/// par ligne (« clé : valeur »). Clés lues : `titre`, `genere`, `donnees_jusqu_au`, `source`, `lacunes`. Les autres
/// lignes de l'en-tête sont ignorées. Sans en-tête complet, tout le texte est le corps du rapport.
struct ResearchReportHeader: Equatable {
    let title: String?
    /// Date du calcul sur le Mac.
    let generated: Date?
    /// Dernière donnée de l'iPhone prise en compte par le calcul.
    let dataThrough: Date?
    /// Qui a produit le rapport, et avec quel outil.
    let source: String?
    /// Ce qui manque dans les données, d'après l'auteur du rapport.
    let gaps: String?
    /// Texte du rapport, sans l'en-tête.
    let body: String

    init(text: String) {
        var fields: [String: String] = [:]
        var body = text
        let lines = text.components(separatedBy: "\n")
        func isFence(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespacesAndNewlines) == "---" }
        if let first = lines.first, isFence(first), let end = lines.dropFirst().firstIndex(where: isFence) {
            for line in lines[1..<end] {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty, !value.isEmpty, fields[key] == nil { fields[key] = value }
            }
            body = lines[(end + 1)...].drop { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: "\n")
        }
        self.body = body
        title = fields["titre"] ?? Self.firstHeading(body)
        generated = fields["genere"].flatMap(Self.date)
        dataThrough = fields["donnees_jusqu_au"].flatMap(Self.date)
        source = fields["source"]
        gaps = fields["lacunes"]
    }

    /// Premier intertitre du texte (« # Titre », « ## Titre »), sans ses dièses.
    static func firstHeading(_ text: String) -> String? {
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("#") else { continue }
            let heading = trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespacesAndNewlines)
            if !heading.isEmpty { return heading }
        }
        return nil
    }

    /// Date d'un en-tête : horodatage ISO 8601 complet, « AAAA-MM-JJ HH:MM » ou « AAAA-MM-JJ » (heure de l'iPhone).
    static func date(_ text: String) -> Date? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: value) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: value) { return date }
        let plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        plain.calendar = Calendar(identifier: .gregorian)
        plain.isLenient = false
        for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            plain.dateFormat = format
            if let date = plain.date(from: value) { return date }
        }
        return nil
    }
}

/// Un rapport de recherche présent sur l'iPhone.
struct ResearchReport: Identifiable, Equatable {
    enum Kind: Equatable { case text, pdf }

    /// Nom du fichier dans le dossier des rapports.
    let id: String
    let kind: Kind
    let title: String
    let generated: Date?
    let dataThrough: Date?
    let source: String?
    let gaps: String?
    /// Date de la copie sur l'iPhone.
    let imported: Date
    let bytes: Int

    /// Date qui classe le rapport : celle du calcul, sinon celle de la copie.
    var sortDate: Date { generated ?? imported }

    /// « 09/01/2026 à 22 h 05 ».
    static func dayTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "dd/MM/yyyy 'à' H 'h' mm"
        return formatter.string(from: date)
    }

    var generatedText: String { generated.map { "Calculé le " + Self.dayTime($0) } ?? "Date du calcul non indiquée" }

    var sourceText: String { source ?? "Provenance non indiquée" }

    /// Âge des données du rapport : « il y a 3 h », « il y a 4 jours ». nil sans date de données, ou si elle est
    /// postérieure à maintenant (horloge ou en-tête douteux : on n'affiche pas un âge faux).
    func lagText(now: Date) -> String? {
        guard let dataThrough else { return nil }
        let seconds = now.timeIntervalSince(dataThrough)
        guard seconds >= 0 else { return nil }
        if seconds < 3600 { return "il y a moins d’une heure" }
        if seconds < 86400 { return "il y a \(Int(seconds / 3600)) h" }
        let days = Int(seconds / 86400)
        return "il y a \(days) jour\(days > 1 ? "s" : "")"
    }

    /// « Données jusqu’au 09/01/2026 à 22 h 00 (il y a 3 h) », ou la mention que le rapport ne le dit pas.
    func dataThroughText(now: Date) -> String {
        guard let dataThrough else { return "Dernière donnée prise en compte non indiquée" }
        return "Données jusqu’au " + Self.dayTime(dataThrough) + (lagText(now: now).map { " (\($0))" } ?? "")
    }
}

/// Dossier des rapports de recherche sur l'iPhone. Chaque fichier est une copie : l'original reste sur le Mac.
struct ResearchReportStore {
    enum ImportError: Error, Equatable {
        case unsupportedType, tooLarge, unreadable

        var message: String {
            switch self {
            case .unsupportedType:
                return "Ce fichier n’est pas un rapport : seuls les fichiers texte (.md, .txt) et PDF sont acceptés."
            case .tooLarge: return "Ce rapport dépasse 5 Mo : il n’a pas été copié."
            case .unreadable: return "Ce fichier est illisible : il n’a pas été copié."
            }
        }
    }

    /// Taille maximale d'un rapport.
    static let maxBytes = 5_000_000

    let directory: URL

    /// Dossier propre à l'application, hors des données de traitement.
    static var standard: ResearchReportStore {
        ResearchReportStore(directory: URL.applicationSupportDirectory.appendingPathComponent("Recherche", isDirectory: true))
    }

    static func kind(of name: String) -> ResearchReport.Kind? {
        switch (name as NSString).pathExtension.lowercased() {
        case "md", "txt": return .text
        case "pdf": return .pdf
        default: return nil
        }
    }

    /// Nom de fichier sans séparateur de dossier ni point de tête : la copie ne sort jamais du dossier des rapports.
    static func safeName(_ name: String) -> String {
        var clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while clean.hasPrefix(".") { clean.removeFirst() }
        return clean.isEmpty ? "rapport" : clean
    }

    private func files() -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls.filter {
            Self.kind(of: $0.lastPathComponent) != nil
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    /// Nombre de rapports, sans les ouvrir (ligne de la Configuration).
    var count: Int { files().count }

    func url(of report: ResearchReport) -> URL { directory.appendingPathComponent(report.id) }

    /// Rapports présents, du plus récent au plus ancien.
    func reports() -> [ResearchReport] {
        files().compactMap(report(at:)).sorted { $0.sortDate == $1.sortDate ? $0.id < $1.id : $0.sortDate > $1.sortDate }
    }

    private func report(at url: URL) -> ResearchReport? {
        let name = url.lastPathComponent
        guard let kind = Self.kind(of: name) else { return nil }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        var header: ResearchReportHeader?
        if kind == .text, let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) {
            header = ResearchReportHeader(text: text)
        }
        return ResearchReport(id: name, kind: kind, title: header?.title ?? (name as NSString).deletingPathExtension,
                              generated: header?.generated, dataThrough: header?.dataThrough, source: header?.source,
                              gaps: header?.gaps, imported: values?.contentModificationDate ?? .distantPast,
                              bytes: values?.fileSize ?? 0)
    }

    /// Texte d'un rapport, sans son en-tête ; nil pour un PDF ou un fichier illisible.
    func text(of report: ResearchReport) -> String? {
        guard report.kind == .text, let data = try? Data(contentsOf: url(of: report)),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return ResearchReportHeader(text: text).body
    }

    /// Copie un fichier dans le dossier des rapports, sans jamais remplacer un rapport existant.
    @discardableResult
    func add(from source: URL) throws -> ResearchReport {
        let name = Self.safeName(source.lastPathComponent)
        guard let kind = Self.kind(of: name) else { throw ImportError.unsupportedType }
        guard let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw ImportError.unreadable }
        guard size <= Self.maxBytes else { throw ImportError.tooLarge }
        guard let data = try? Data(contentsOf: source) else { throw ImportError.unreadable }
        guard data.count <= Self.maxBytes else { throw ImportError.tooLarge }
        if kind == .text, String(data: data, encoding: .utf8) == nil { throw ImportError.unreadable }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = freeURL(for: name)
            try data.write(to: target, options: [.atomic, .completeFileProtection])
            guard let report = report(at: target) else { throw ImportError.unreadable }
            return report
        } catch let error as ImportError {
            throw error
        } catch {
            throw ImportError.unreadable
        }
    }

    private func freeURL(for name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        let suffix = (name as NSString).pathExtension
        var candidate = directory.appendingPathComponent(name)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base) (\(number)).\(suffix)")
            number += 1
        }
        return candidate
    }

    /// Retire la copie de l'iPhone. L'original reste sur le Mac.
    func remove(_ report: ResearchReport) throws {
        try FileManager.default.removeItem(at: url(of: report))
    }
}
