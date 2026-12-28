import Foundation

/// Bilans médicaux saisis par la personne (V106, lot HI). Rangés dans un fichier à part sur l'iPhone, jamais
/// transmis : seul un partage demandé à l'écran les fait sortir de l'application. Les valeurs sont gardées telles
/// que le laboratoire les a rendues, sans conversion ni interprétation.
enum MedicalKind: String, Codable, CaseIterable, Identifiable {
    case hba1c, creatinine, egfr, albuminCreatinine, urea, bloodPressure, qualityOfLife, mriReport

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hba1c: "HbA1c"
        case .creatinine: "Créatinine"
        case .egfr: "DFG (tel que rendu par le laboratoire)"
        case .albuminCreatinine: "Rapport albumine sur créatinine"
        case .urea: "Urée"
        case .bloodPressure: "Tension"
        case .qualityOfLife: "Note de qualité de vie"
        case .mriReport: "Compte rendu d’IRM BOLD"
        }
    }

    /// Unités proposées, telles qu'elles figurent sur les comptes rendus. Vide : la saisie est un texte.
    var units: [String] {
        switch self {
        case .hba1c: ["%", "mmol/mol"]
        case .creatinine: ["µmol/L", "mg/L"]
        case .egfr: ["mL/min/1,73 m²", "mL/min"]
        case .albuminCreatinine: ["mg/g", "mg/mmol"]
        case .urea: ["mmol/L", "g/L"]
        case .bloodPressure: ["mmHg"]
        case .qualityOfLife, .mriReport: []
        }
    }

    var isText: Bool { units.isEmpty }

    /// Vrai : le laboratoire peut rendre une borne (« < 3 », « > 90 ») à la place d'une valeur.
    var allowsBound: Bool { !isText && self != .bloodPressure }
}

struct MedicalEntry: Codable, Equatable, Identifiable {
    /// Bornes qu'un laboratoire peut rendre.
    static let bounds = ["<", ">"]

    var id = UUID()
    var kind: MedicalKind
    /// Date du prélèvement, de la mesure ou du compte rendu, telle que déclarée.
    var date: Date
    /// Heure de la saisie dans l'application.
    var recordedAt: Date
    /// « < » ou « > » quand le laboratoire rend une borne et non une valeur.
    var bound: String?
    var value: Double?
    /// Diastolique d'une tension.
    var secondValue: Double?
    var unit: String?
    var text: String?
    /// Laboratoire, soignant ou appareil, tel que saisi.
    var source: String
    /// Heure du retrait par la personne. La saisie reste dans le fichier, mais n'est plus affichée ni exportée.
    var withdrawnAt: Date?

    /// Valeur en clair, dans son unité d'origine.
    var display: String {
        if kind.isText { return text ?? "indisponible" }
        guard let value else { return "indisponible" }
        var result = (bound.map { "\($0) " } ?? "") + Self.number(value)
        if kind == .bloodPressure { result += "/" + (secondValue.map(Self.number) ?? "indisponible") }
        return result + (unit.map { " \($0)" } ?? "")
    }

    static func number(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.maximumFractionDigits = 3
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    var sourceText: String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "source non renseignée" : trimmed
    }

    /// Saisie du formulaire. nil tant qu'il manque une valeur lisible et positive, une unité de la liste ou une date
    /// passée.
    static func make(kind: MedicalKind, date: Date, now: Date, bound: String? = nil, value: String, secondValue: String,
                     unit: String, text: String, source: String) -> MedicalEntry? {
        func number(_ string: String) -> Double? {
            let cleaned = string.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            return Double(cleaned).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
        guard date <= now else { return nil }
        var entry = MedicalEntry(kind: kind, date: date, recordedAt: now, source: source)
        if kind.isText {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            entry.text = trimmed
        } else {
            guard let first = number(value), kind.units.contains(unit) else { return nil }
            if let bound {
                guard kind.allowsBound, bounds.contains(bound) else { return nil }
                entry.bound = bound
            }
            entry.value = first
            entry.unit = unit
            if kind == .bloodPressure {
                guard let second = number(secondValue) else { return nil }
                entry.secondValue = second
            }
        }
        return entry
    }
}

enum MedicalRecords {
    enum Failure: Error { case unreadable }

    static let fileName = "suivi-medical.json"

    /// Espace partagé avec Loop quand il existe (comme les autres données de Gluciprote), sinon dossier de
    /// l'application.
    static var defaultURL: URL {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier)?
            .appendingPathComponent("Library/Application Support/Glucoprot", isDirectory: true)
            ?? URL.applicationSupportDirectory
        return base.appendingPathComponent(fileName)
    }

    /// Fichier absent : liste vide. Fichier illisible : erreur, pour ne jamais l'écraser ni le faire passer pour vide.
    static func load(from url: URL = defaultURL) throws -> [MedicalEntry] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let data = try? Data(contentsOf: url), let entries = try? JSONDecoder().decode([MedicalEntry].self, from: data)
        else { throw Failure.unreadable }
        return entries
    }

    /// Saisies encore affichées : celles que la personne n'a pas retirées.
    static func active(_ entries: [MedicalEntry]) -> [MedicalEntry] {
        entries.filter { $0.withdrawnAt == nil }
    }

    static func add(_ entry: MedicalEntry, to url: URL = defaultURL) throws {
        try write(load(from: url) + [entry], to: url)
    }

    /// Retire une saisie de l'écran et du rapport. Rien n'est effacé : la saisie garde sa place dans le fichier,
    /// avec l'heure du retrait.
    static func withdraw(_ id: UUID, at date: Date, from url: URL = defaultURL) throws {
        var entries = try load(from: url)
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].withdrawnAt == nil else { return }
        entries[index].withdrawnAt = date
        try write(entries, to: url)
    }

    private static func write(_ entries: [MedicalEntry], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }
}
