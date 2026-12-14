import Foundation

/// Repas en cours de saisie, écrit sur disque à chaque ajout (photo comprise) et rechargé au lancement (v99 point 2).
/// Le fichier vit à côté de `glucoprot.json` dans l'App Group : la garde d'installation (le script de garde de l'installation)
/// le lit depuis le Mac pour refuser une installation qui perdrait un repas reconnu mais pas enregistré.
struct MealDraftSnapshot: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var food: Food
        var quantity: Double
        var mode: QuantityMode
    }

    var savedAt: Date
    var entries: [Entry]
    var moment: MealMoment?
    var platePhotos: [Data]
    var plateEstimate: PlateEstimate?

    init(savedAt: Date, entries: [Entry], moment: MealMoment? = nil, platePhotos: [Data] = [], plateEstimate: PlateEstimate? = nil) {
        self.savedAt = savedAt
        self.entries = entries
        self.moment = moment
        self.platePhotos = platePhotos
        self.plateEstimate = plateEstimate
    }

    /// Décodage tolérant : une clé absente prend sa valeur par défaut, un aliment illisible est sauté.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt) ?? .distantPast
        entries = ((try? container.decodeIfPresent([Lenient<Entry>].self, forKey: .entries)) ?? []).compactMap(\.value)
        moment = try? container.decodeIfPresent(MealMoment.self, forKey: .moment)
        platePhotos = (try? container.decodeIfPresent([Data].self, forKey: .platePhotos)) ?? []
        plateEstimate = try? container.decodeIfPresent(PlateEstimate.self, forKey: .plateEstimate)
    }

    private struct Lenient<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    /// Rien à reprendre : aucun aliment (une photo seule ne vaut pas un repas).
    var isEmpty: Bool { entries.isEmpty }
}

enum MealDraftStore {
    /// Au-delà, un brouillon retrouvé au lancement est signalé comme « repas reconnu pas enregistré ».
    static let reminderAfter: TimeInterval = 30 * 60
    static let fileName = "meal-draft.json"

    /// Dossier de l'App Group (à défaut, Documents), à côté de `glucoprot.json`.
    static var defaultURL: URL {
        let folder = Store.sharedURL?.deletingLastPathComponent()
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return folder.appendingPathComponent(fileName)
    }

    /// Écrit le brouillon. Sans aliment, le fichier est remplacé par un brouillon vide (rien n'est supprimé).
    @discardableResult
    static func write(_ snapshot: MealDraftSnapshot, to url: URL = defaultURL) -> Bool {
        guard let data = try? JSONEncoder().encode(snapshot) else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    /// Brouillon à reprendre ; nil si le fichier manque, est illisible (ignoré sans plantage, laissé en place) ou vide.
    static func read(from url: URL = defaultURL) -> MealDraftSnapshot? {
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(MealDraftSnapshot.self, from: data),
              !snapshot.isEmpty else { return nil }
        return snapshot
    }

    /// Enregistrement réussi : le brouillon est vidé (fichier remplacé par un brouillon vide, jamais supprimé).
    static func markSaved(at url: URL = defaultURL, now: Date = .now) {
        write(MealDraftSnapshot(savedAt: now, entries: []), to: url)
    }

    /// Texte du rappel quand le brouillon retrouvé est ancien ; nil sinon.
    static func reminder(for snapshot: MealDraftSnapshot, now: Date = .now) -> String? {
        let age = now.timeIntervalSince(snapshot.savedAt)
        guard age >= reminderAfter else { return nil }
        let minutes = Int(age / 60)
        let since = minutes >= 120 ? "il y a \(minutes / 60) h" : "il y a \(minutes) min"
        return "Repas reconnu, pas enregistré (\(since)). Ses aliments ont été rechargés : vérifie-les puis enregistre-le."
    }
}

import SwiftUI

/// Rappel en tête de l'écran Repas : un repas reconnu mais pas enregistré a été retrouvé.
struct MealDraftReminder: View {
    let text: String
    var onDismiss: () -> Void

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                Text(text).font(.subheadline)
                Spacer(minLength: 0)
                Button("Compris", action: onDismiss).font(.caption.bold()).buttonStyle(.borderless)
            }
            .listRowBackground(Theme.warningSoft)
        }
    }
}
