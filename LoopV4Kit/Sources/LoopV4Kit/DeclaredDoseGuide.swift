//
//  DeclaredDoseGuide.swift
//  LoopV4Kit
//
//  Dose déclarée que le retrait automatique n'a pas pu enlever de Loop (trois échecs) : elle est peut-être comptée
//  deux fois. Texte du guide pour la retirer à la main (V104). Les libellés entre guillemets
//  sont ceux de l'application : les changer ici quand un écran change.
//

import Foundation
import SwiftUI

public struct DeclaredDoseGuide: Equatable, Sendable, Identifiable {
    /// Identifiant de la dose (`InsulinLogEntry.id`).
    public let id: String
    public let date: Date
    /// « Bolus de 5 U » : le titre de la ligne du Log.
    public let summary: String
    /// « 5 U ».
    public let amount: String

    public init(entry: InsulinLogEntry) {
        id = entry.id
        date = entry.date
        summary = entry.summary
        amount = (entry.units.map(LoopActions.number) ?? "?") + " U"
    }

    /// Doses à retirer à la main : bolus déclarés, abandonnés après trois échecs, de moins de 20 h et encore comptés.
    /// Jamais un bolus envoyé par Loop, programmé sur la pompe ou parti au simulateur.
    public static func pending(entries: [InsulinLogEntry], ledger: DeclaredRemovalLedger, now: Date) -> [DeclaredDoseGuide] {
        entries.filter { entry in
            entry.kind == .bolus && entry.declared && entry.pumpProgrammed != true && entry.simulator != true
                && entry.removedFromLoop == nil && entry.date <= now
                && now.timeIntervalSince(entry.date) < InsulinLogRow.bolusDeletionWindow
                && ledger.hasGivenUp(entry.id)
        }
        .sorted { $0.date > $1.date }
        .map(DeclaredDoseGuide.init(entry:))
    }

    /// Passé cette heure, le Log ne propose plus la suppression.
    public var deadline: Date { date.addingTimeInterval(InsulinLogRow.bolusDeletionWindow) }

    public func time(_ timeZone: TimeZone = .current) -> String { Self.format(date, "HH:mm", timeZone) }

    public func headline(timeZone: TimeZone = .current) -> String {
        "Dose déclarée de \(amount) (\(time(timeZone))) : peut-être comptée deux fois."
    }

    /// Texte court de l'alerte (la notification d'iOS coupe les longs textes).
    public func alertText(timeZone: TimeZone = .current) -> String {
        "La dose déclarée de \(amount) (\(time(timeZone))) est peut-être comptée deux fois. Ouvre ☰, Log : le guide est en haut de l'écran."
    }

    /// Mise en garde obligatoire, montrée juste avant le bouton de suppression.
    public var warning: String {
        "Attention : si tu t'es vraiment injecté au stylo en plus de la pompe, ou si la pompe n'a pas ce bolus, ne supprime pas. Cette dose doit rester comptée : effacer une vraie dose ferait envoyer trop d'insuline."
    }

    public func steps(timeZone: TimeZone = .current) -> [String] {
        let hour = time(timeZone)
        return [
            "Vérifie que c'est la même insuline : dans le Log, la pompe doit avoir un bolus « ✅ Injecté » de \(amount) vers \(hour). Sinon, ne supprime rien. Si tu t'es aussi injecté au stylo, arrête ici : cette dose est vraie, ne la supprime pas.",
            "Ouvre ☰, puis « Log » (rubrique INSULINE).",
            "Trouve la ligne « \(summary) » à \(hour), marquée « 🖊 Déclaré ».",
            "Balaie-la vers la gauche, touche « Supprimer », puis valide avec Face ID.",
            "Contrôle : la ligne porte « Effacée dans Loop le », suivi de la date. Puis dans l'onglet « Loop », « Insuline active » doit avoir baissé de ce qui restait de cette dose (souvent moins de \(amount)).",
            "Si la suppression échoue : déverrouille l'iPhone, ferme puis rouvre Gluciprote, et recommence.",
            "Si elle échoue encore : onglet « Loop », touche le graphique « Insuline active », puis « Insuline ne venant pas de la pompe ». Balaie vers la gauche la ligne « Dosage manuel » de \(amount) à \(hour) et touche « Supprimer ». Ne touche pas à « Supprimer tout ». Cet écran ne demande pas Face ID. La ligne du Log sera marquée à la boucle suivante.",
        ]
    }

    public func deadlineText(timeZone: TimeZone = .current) -> String {
        "À faire avant le \(Self.format(deadline, "dd/MM", timeZone)) à \(Self.format(deadline, "HH:mm", timeZone)) (20 h après la dose)."
    }

    private static func format(_ date: Date, _ format: String, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}

/// En haut de l'onglet Log : une section par dose à retirer à la main. `delete` : nil quand la suppression n'est pas
/// branchée ; sinon le même chemin que le balayage (Face ID puis retrait).
struct DeclaredDoseGuideSections: View {
    let doses: [DeclaredDoseGuide]
    let delete: ((DeclaredDoseGuide) -> Void)?

    var body: some View {
        ForEach(doses) { dose in
            Section {
                Text(dose.headline()).font(.headline)
                ForEach(Array(dose.steps().enumerated()), id: \.offset) { index, step in
                    Text("\(index + 1). \(step)").font(.subheadline)
                }
                Text(dose.deadlineText()).font(.subheadline.weight(.semibold))
                Text(dose.warning).font(.subheadline.weight(.bold)).foregroundStyle(.red)
                if let delete {
                    Button("Supprimer cette dose", systemImage: "trash", role: .destructive) { delete(dose) }
                }
            } header: {
                Text("Dose à retirer à la main")
            }
        }
    }
}
