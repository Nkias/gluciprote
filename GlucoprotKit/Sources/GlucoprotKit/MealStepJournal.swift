import Foundation

/// Cause d'une sortie anticipée de `save()` : aucune ne se fait plus en silence (v99 point 2).
enum MealSaveExit: String, CaseIterable {
    case alreadySending, dosePending, sensorFaultyNoGlucose, draftAlreadyRecorded, loopAutomaticUnavailable, loopRefusedCarbs

    /// Texte affiché à la personne.
    var message: String {
        switch self {
        case .alreadySending: "Un enregistrement est déjà en cours : attends sa fin avant d'en lancer un autre."
        case .dosePending: "Une dose du repas précédent est encore en attente d'envoi : le repas n'a pas été enregistré. Attends la fin du compte à rebours."
        case .sensorFaultyNoGlucose: "Capteur déclaré défaillant : saisis ta glycémie au doigt avant d'enregistrer ce repas."
        case .draftAlreadyRecorded: "Ce repas préparé est déjà enregistré : rien n'a été envoyé une seconde fois."
        case .loopAutomaticUnavailable: "Le repas automatique en cours n'a pas pu être repris : le repas n'a pas été enregistré."
        case .loopRefusedCarbs: "Loop n'a pas enregistré les glucides : le repas n'a pas été enregistré."
        }
    }
}

/// Journal des étapes de l'écran Repas : une ligne JSON par étape, ajoutée à la suite, jamais réécrite.
/// Même dossier que le brouillon (App Group), pour qu'un diagnostic depuis le Mac le lise avec le reste.
enum MealStepJournal {
    static let fileName = "meal-steps.jsonl"

    static var defaultURL: URL {
        MealDraftStore.defaultURL.deletingLastPathComponent().appendingPathComponent(fileName)
    }

    /// Une ligne du journal (fonction pure).
    static func line(step: String, detail: String = "", at date: Date = .now) -> String {
        let object: [String: String] = ["at": ISO8601DateFormatter().string(from: date), "step": step, "detail": detail]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func record(_ step: String, detail: String = "", at date: Date = .now, to url: URL = defaultURL) {
        guard let data = (line(step: step, detail: detail, at: date) + "\n").data(using: .utf8) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Sortie anticipée de `save()` : la cause est notée, et son texte rendu pour l'affichage.
    @discardableResult
    static func recordExit(_ exit: MealSaveExit, at date: Date = .now, to url: URL = defaultURL) -> String {
        record("save.exit", detail: "\(exit.rawValue) : \(exit.message)", at: date, to: url)
        return exit.message
    }
}
