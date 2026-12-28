import Foundation

/// Photos d'assiette hors de glucoprot.json (V104). La migration et les repas ne suppriment aucune photo.
enum PlatePhotoFiles {
    static func folder(for main: URL = Store.fileURL) -> URL {
        main.deletingLastPathComponent().appendingPathComponent("plate-photos", isDirectory: true)
    }

    /// Identifiant du repas, rang et empreinte : la même photo garde le même nom.
    static func name(meal: UUID, index: Int, data: Data) -> String {
        "\(meal.uuidString)-\(index)-\(FullBackup.sha256(data).prefix(12)).jpg"
    }

    /// Tout ou rien par repas : les photos ne quittent le repas que si chaque fichier est écrit puis relu à l'identique.
    static func externalized(_ meal: Meal, in folder: URL,
                             write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) -> Meal {
        guard let photos = meal.platePhotos else { return meal }
        var copy = meal
        copy.platePhotos = nil
        guard !photos.isEmpty else { return copy }
        var names: [String] = []
        for (index, data) in photos.enumerated() {
            let file = name(meal: meal.id, index: index, data: data)
            let url = folder.appendingPathComponent(file)
            if (try? Data(contentsOf: url)) != data {
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try write(data, url)
                } catch { return meal }
                guard (try? Data(contentsOf: url)) == data else { return meal }
            }
            names.append(file)
        }
        copy.photoFiles = names
        return copy
    }

    /// Repas sans leurs photos incluses. Rien n'est retiré tant que la copie du fichier d'origine n'a pas réussi.
    static func migrated(_ meals: [Meal], main: URL) -> [Meal] {
        guard meals.contains(where: { $0.platePhotos != nil }), preserveOriginal(main) else { return meals }
        let folder = folder(for: main)
        return meals.map { externalized($0, in: folder) }
    }

    /// Copie du fichier principal avant la première migration, jamais remplacée. Faux : ne pas migrer.
    static func preserveOriginal(_ main: URL) -> Bool {
        let manager = FileManager.default
        let target = main.deletingPathExtension().appendingPathExtension("avant-photos.json")
        if manager.fileExists(atPath: target.path) { return true }
        let partial = target.appendingPathExtension("tmp")
        try? manager.removeItem(at: partial) // reste d'une copie interrompue, créé par cette fonction
        do {
            try manager.copyItem(at: main, to: partial)
            guard try Data(contentsOf: partial) == Data(contentsOf: main) else { return false }
            try manager.moveItem(at: partial, to: target)
            return true
        } catch { return false }
    }
}
