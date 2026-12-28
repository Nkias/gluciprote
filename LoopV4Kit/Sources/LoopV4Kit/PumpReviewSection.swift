import SwiftUI
import LocalAuthentication

struct PumpReviewList {
    let priority: PumpCheckEntry?
    let pending: [PumpCheckEntry]
    let history: [PumpCheckEntry]

    init(_ entries: [PumpCheckEntry], focus: String?) {
        let ordered = entries.sorted { $0.detectedAt > $1.detectedAt }
        priority = ordered.first { $0.id == focus }
        pending = ordered.filter { $0.status == .awaitingConfirmation && !$0.discrepancy.hasNoBolusRecord && $0.id != focus }
        history = ordered.filter { ($0.status != .awaitingConfirmation || $0.discrepancy.hasNoBolusRecord) && $0.id != focus }
    }

    static func canAnswer(_ id: String, in entries: [PumpCheckEntry]) -> Bool {
        let matches = entries.filter { $0.id == id }
        return matches.count == 1 && matches.first?.status == .awaitingConfirmation
            && matches.first?.discrepancy.hasNoBolusRecord == false
    }
}

public struct PumpReviewSection: View {
    private let focus: String?
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [PumpCheckEntry] = []
    @State private var problem: String?
    @State private var busy = false
    @State private var loaded = false

    public init(focus: String? = nil) { self.focus = focus }

    public var body: some View {
        let review = PumpReviewList(entries, focus: focus)
        Section {
            if let priority = review.priority { row(priority) }
            else if focus != nil && loaded {
                Text("Cet écart n’est plus disponible. Aucune correction n’a été effectuée ici.")
            }
            ForEach(review.pending) { entry in row(entry) }
            if !review.history.isEmpty {
                DisclosureGroup("Historique des vérifications") {
                    ForEach(review.history) { entry in row(entry) }
                }
            }
        } header: {
            if !entries.isEmpty || focus != nil { Text("Vérification de la pompe") }
        }
        .onAppear { reload() }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in reload() }
        .alert("Vérification", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("Fermer", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    private func row(_ entry: PumpCheckEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(entry.detectedAt.formatted(date: .abbreviated, time: .standard)).font(.caption)
            Text(entry.displayNotice.replacingOccurrences(of: " Corriger l'insuline active ?", with: ""))
            #if targetEnvironment(simulator)
            DisclosureGroup("Détail de l’écart") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Mesure du capteur non reliée à cet écart.")
                    Text("Décision initiale non documentée dans cette fiche.")
                    Text("Commande initiale non confirmée par cette fiche.")
                    Text("Journal Loop · \(entry.discrepancy.loopUnits.formatted()) U")
                    if entry.discrepancy.ambiguousMatch == true { Text("Correspondance de pompe incertaine") }
                    else if entry.discrepancy.hasNoBolusRecord { Text("Historique de pompe incomplet") } else { Text("Historique pompe · \(entry.discrepancy.pumpUnits.formatted()) U") }
                    Text("La comparaison des journaux ne prouve pas quelle commande a été exécutée.")
                    Text("Début de la période · \(entry.discrepancy.start.formatted())")
                }.font(.footnote)
            }
            #endif
            if entry.status == .awaitingConfirmation && !entry.discrepancy.hasNoBolusRecord {
                Text("La correction modifie l’historique utilisé pour les prochains calculs. Elle ne commande pas la pompe.")
                    .font(.footnote)
                Button("Corriger après vérification") { answer(entry.id, accept: true) }
                Button("Ne pas corriger") { answer(entry.id, accept: false) }
                Button("Examiner plus tard") { dismiss() }
            } else {
                Text(state(entry)).font(.subheadline.bold())
            }
            if let date = entry.confirmedAt { Text("Confirmation le \(date.formatted())").font(.caption) }
            if let date = entry.appliedAt { Text("Application le \(date.formatted())").font(.caption) }
            if let date = entry.undoneAt { Text("Annulation le \(date.formatted())").font(.caption) }
        }
        .buttonStyle(.borderless)
        .disabled(busy)
    }

    private func state(_ entry: PumpCheckEntry) -> String {
        if entry.resolvedByMatchAt != nil { return "Concordance retrouvée" }
        if entry.discrepancy.pausedByBolus == true && entry.status == .observed { return "Écart normal, rien à faire" }
        if entry.discrepancy.hasNoBolusRecord && entry.appliedAt == nil &&
            (entry.status == .awaitingConfirmation || entry.status == .confirmed) {
            return "Délivrance inconnue. Correction bloquée."
        }
        switch entry.status {
        case .observed: return "Observation uniquement"
        case .confirmed: return entry.appliedAt == nil ? "Confirmation reçue, application en attente" : "Correction appliquée"
        case .corrected: return "Correction appliquée"
        case .declined: return "Correction refusée"
        case .undone: return "Correction annulée"
        case .awaitingConfirmation: return "À vérifier"
        }
    }

    private func reload() {
        entries = PumpCheckJournal.shared.entries
        loaded = true
    }

    private func answer(_ id: String, accept: Bool) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false; reload() }
            do {
                let reason = accept ? "Confirmer la correction de l’historique" : "Confirmer le refus de correction"
                guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { return }
            } catch {
                problem = "Identification non validée. La demande reste disponible."
                return
            }
            guard PumpReviewList.canAnswer(id, in: PumpCheckJournal.shared.entries) else {
                problem = "Cette demande n’est plus en attente."
                return
            }
            let commands = PumpCheckCommands.shared
            guard let command = accept ? commands.confirm : commands.decline else {
                problem = "La vérification est indisponible. Réessaie plus tard."
                return
            }
            command(id)
            if PumpCheckJournal.shared.entries.first(where: { $0.id == id })?.status == .awaitingConfirmation {
                problem = "La réponse n’a pas pu être confirmée."
            }
        }
    }
}
