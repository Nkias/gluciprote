import SwiftUI

/// Repas noté dans Loop (« Je mange » ou saisie dans Loop) que Gluciprote n'a pas dans son journal, avec le bolus qui l'accompagne.
/// Cause du point 20 : un bolus de repas annoncé dans Loop n'avait aucun repas de Gluciprote à rejoindre et Journée le rangeait
/// donc parmi les « Bolus de correction ». Les glucides de Loop sont maintenant rapprochés du bolus (fonction pure).
struct LoopAnnouncedMeal: Identifiable, Hashable {
    var id: UUID { entryID }
    let entryID: UUID
    let date: Date
    let carbs: Double
    let doses: [InsulinDelivery]
    var units: Double { doses.reduce(0) { $0 + $1.units } }
    /// Plus d'un bolus dans la fenêtre : aucun choix, dose affichée « non attribuée » (les bolus restent comptés à part).
    var doseUnassigned: Bool { doses.isEmpty }
}

enum LoopAnnouncedMeals {
    /// Un bolus rejoint les glucides de Loop notés de 35 min avant à 5 min après son heure (même fenêtre que `CorrectionBoluses.attached`).
    static let before = CorrectionBoluses.attachAfter
    static let after = CorrectionBoluses.attachBefore

    /// `entries` : glucides de Loop ; ceux déjà liés à un repas de Gluciprote sont écartés (`linkedEntryIDs`). Appariement un pour un, du
    /// plus proche au plus éloigné. Un bolus sans entrée reste « correction ». Une entrée sans bolus n'est pas affichée.
    static func pair(boluses: [InsulinDelivery], entries: [LoopCarbEntry], linkedEntryIDs: Set<UUID>)
        -> (meals: [LoopAnnouncedMeal], remaining: [InsulinDelivery]) {
        let free = entries.filter { $0.grams > 0 && !linkedEntryIDs.contains($0.id) }
        // Paires dans la fenêtre, de la plus proche à la plus éloignée : un bolus ne sert qu'une entrée, une entrée qu'un bolus.
        var pairs: [(dose: InsulinDelivery, entry: LoopCarbEntry, gap: TimeInterval)] = []
        for dose in boluses {
            for entry in free where dose.start >= entry.date.addingTimeInterval(-after) && dose.start <= entry.date.addingTimeInterval(before) {
                pairs.append((dose, entry, abs(dose.start.timeIntervalSince(entry.date))))
            }
        }
        // Plus d'un bolus pour la même entrée : on ne choisit pas (affichage seul), les bolus restent des bolus libres.
        let ambiguous = Set(Dictionary(grouping: pairs, by: { $0.entry.id }).filter { $0.value.count > 1 }.keys)
        pairs = pairs.filter { !ambiguous.contains($0.entry.id) }
        pairs.sort { $0.gap < $1.gap }
        var usedDoses = Set<UUID>(), usedEntries = Set<UUID>()
        var assigned: [UUID: InsulinDelivery] = [:]
        for pair in pairs where !usedDoses.contains(pair.dose.id) && !usedEntries.contains(pair.entry.id) {
            usedDoses.insert(pair.dose.id)
            usedEntries.insert(pair.entry.id)
            assigned[pair.entry.id] = pair.dose
        }
        let remaining = boluses.filter { !usedDoses.contains($0.id) }.sorted { $0.start < $1.start }
        let meals = free.sorted { $0.date < $1.date }.compactMap { entry -> LoopAnnouncedMeal? in
            if let dose = assigned[entry.id] { return LoopAnnouncedMeal(entryID: entry.id, date: entry.date, carbs: entry.grams, doses: [dose]) }
            return ambiguous.contains(entry.id) ? LoopAnnouncedMeal(entryID: entry.id, date: entry.date, carbs: entry.grams, doses: []) : nil
        }
        return (meals, remaining)
    }
}

/// Ligne de Journée d'un repas noté dans Loop : heure, glucides estimés et dose, comme un repas.
struct LoopAnnouncedMealRow: View {
    @Environment(Store.self) private var store
    let meal: LoopAnnouncedMeal

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(meal.date.formatted(date: .omitted, time: .shortened)).font(.headline)
                    Text("Repas noté dans Loop").font(.subheadline).foregroundStyle(.secondary)
                }
                Text("\(meal.carbs.fr()) g glucides estimés").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Label(meal.doseUnassigned ? "dose non attribuée" : "\(meal.units.fr(store.settings.bolusDigits)) U", systemImage: "syringe")
                .font(.subheadline.bold())
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.accentSoft, in: Capsule())
        }
    }
}
