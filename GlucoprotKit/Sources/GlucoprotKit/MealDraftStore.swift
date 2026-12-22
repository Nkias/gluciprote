import Foundation
import UserNotifications

/// Repas en cours de saisie, écrit sur disque à chaque ajout (photo comprise) et rechargé au lancement (v99 point 2).
/// Le fichier vit à côté de `glucoprot.json` dans l'App Group : la garde d'installation (le script de garde de l'installation)
/// le lit depuis le Mac pour refuser une installation qui perdrait un repas reconnu mais pas enregistré.
struct MealDraftSnapshot: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var food: Food
        var quantity: Double
        var mode: QuantityMode
    }

    /// Plat reconnu sur photo : ses aliments (rangs dans `entries`), son estimation et le nombre de ses photos (V103).
    struct Dish: Codable, Equatable {
        var entryIndexes: [Int]
        var photoCount: Int
        var estimate: PlateEstimate
    }

    var savedAt: Date
    var entries: [Entry]
    var moment: MealMoment?
    var platePhotos: [Data]
    var plateEstimate: PlateEstimate?
    /// nil : brouillon d'avant la V103, ou plats impossibles à relier à leurs aliments.
    var dishes: [Dish]?

    init(savedAt: Date, entries: [Entry], moment: MealMoment? = nil, platePhotos: [Data] = [], plateEstimate: PlateEstimate? = nil,
         dishes: [Dish]? = nil) {
        self.savedAt = savedAt
        self.entries = entries
        self.moment = moment
        self.platePhotos = platePhotos
        self.plateEstimate = plateEstimate
        self.dishes = dishes
    }

    /// Décodage tolérant : une clé absente prend sa valeur par défaut, un aliment illisible est sauté.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt) ?? .distantPast
        let read = (try? container.decodeIfPresent([Lenient<Entry>].self, forKey: .entries)) ?? []
        entries = read.compactMap(\.value)
        moment = try? container.decodeIfPresent(MealMoment.self, forKey: .moment)
        platePhotos = (try? container.decodeIfPresent([Data].self, forKey: .platePhotos)) ?? []
        plateEstimate = try? container.decodeIfPresent(PlateEstimate.self, forKey: .plateEstimate)
        // Un aliment sauté décale les rangs : les plats ne sont alors plus reliés.
        dishes = entries.count == read.count ? (try? container.decodeIfPresent([Dish].self, forKey: .dishes)) : nil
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
        let written = (try? data.write(to: url, options: .atomic)) != nil
        if url == defaultURL { MealDraftNotification.reschedule(for: snapshot) }
        return written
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

/// Notification « repas pas enregistré », 30 min après la dernière modification du brouillon : une seule, remplacée à
/// chaque ajout, retirée à l'enregistrement ou quand le brouillon est vide (V103).
enum MealDraftNotification {
    static let identifier = "glucoprot.mealDraft.reminder"

    /// Heure du rappel ; nil : aucun (brouillon vide, ou échéance déjà passée).
    static func date(for snapshot: MealDraftSnapshot, now: Date) -> Date? {
        guard !snapshot.isEmpty else { return nil }
        let date = snapshot.savedAt.addingTimeInterval(MealDraftStore.reminderAfter)
        return date > now ? date : nil
    }

    static func text(count: Int) -> String {
        "\(count) aliment\(count > 1 ? "s" : "") en attente depuis 30 min. Rien n'est compté tant que le repas n'est pas enregistré."
    }

    static func reschedule(for snapshot: MealDraftSnapshot, now: Date = .now) {
        // Hors application (tests), le centre de notifications n'existe pas.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        guard let date = date(for: snapshot, now: now) else {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "Repas pas enregistré"
        content.body = text(count: snapshot.entries.count)
        content.sound = .default
        center.add(UNNotificationRequest(identifier: identifier, content: content,
                                         trigger: UNTimeIntervalNotificationTrigger(timeInterval: date.timeIntervalSince(now), repeats: false)))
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
