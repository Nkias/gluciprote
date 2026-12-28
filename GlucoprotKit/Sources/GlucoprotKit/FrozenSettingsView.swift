import SwiftUI

// V106 (lot Q) : écran « Réglages figés et propositions ». Les réglages du moteur sont figés : le bilan quotidien
// propose seulement et un seul réglage change par semaine, sur décision. Rien ne change ici sans un bouton suivi
// d'une confirmation puis d'une identification (Face ID ou code de l'iPhone), comme pour tout ce qui touche aux
// doses automatiques. L'écran affiche des textes préparés par le moteur et ne calcule aucune règle.

/// Ce que l'écran demande au moteur. Implémenté dans l'app Loop (`GlucoprotLoopConnector`) : GlucoprotKit
/// n'importe pas LoopV4Kit.
@MainActor
public protocol FrozenSettingsBridge: AnyObject {
    /// Réglages en service, liste d'attente et historique ; nil : moteur indisponible.
    func frozenSettings() -> LoopFrozenSettings?
    /// Identification du propriétaire de l'iPhone (Face ID ou code) avant tout changement d'un réglage du moteur.
    /// nil : identification réussie. Sinon le message à afficher : rien ne doit alors être modifié.
    func authenticateSettingChange(_ reason: String) async -> String?
    /// Après confirmation et identification (`FrozenSettingsAction.run`) : applique la proposition et rend le
    /// message à afficher. `history` : glycémies du capteur des 4 dernières semaines (comparaison du septième jour).
    func applySettingProposal(_ id: UUID, history: [(date: Date, mgdl: Double)]) -> String
    /// Écarte une proposition : elle reste enregistrée, marquée écartée.
    func dismissSettingProposal(_ id: UUID)
    /// Après confirmation et identification (`FrozenSettingsAction.run`) : le réglage de cette entrée de
    /// l'historique reprend sa valeur précédente.
    func rollBackSetting(_ id: UUID, history: [(date: Date, mgdl: Double)]) -> String
}

/// Textes prêts à afficher, remplis par Loop (`SettingsOverview` de LoopV4Kit).
public struct LoopFrozenSettings: Equatable, Sendable {
    public struct Setting: Equatable, Sendable, Identifiable {
        public var id: String
        public var label: String
        public var value: String
        /// Dernier changement ; nil : valeur d'origine.
        public var changed: Date?

        public init(id: String, label: String, value: String, changed: Date?) {
            self.id = id
            self.label = label
            self.value = value
            self.changed = changed
        }
    }

    public struct Proposal: Equatable, Sendable, Identifiable {
        public var id: UUID
        public var date: Date
        public var label: String
        public var from: String
        public var to: String
        public var reason: String
        public var note: String
        /// Texte de la confirmation demandée avant d'appliquer.
        public var confirmText: String

        public init(id: UUID, date: Date, label: String, from: String, to: String, reason: String, note: String,
                    confirmText: String) {
            self.id = id
            self.date = date
            self.label = label
            self.from = from
            self.to = to
            self.reason = reason
            self.note = note
            self.confirmText = confirmText
        }
    }

    public struct Entry: Equatable, Sendable, Identifiable {
        public var id: UUID
        public var date: Date
        public var text: String
        public var status: String
        public var canRollBack: Bool
        /// Texte de la confirmation demandée avant le retour arrière.
        public var rollbackText: String

        public init(id: UUID, date: Date, text: String, status: String, canRollBack: Bool, rollbackText: String) {
            self.id = id
            self.date = date
            self.text = text
            self.status = status
            self.canRollBack = canRollBack
            self.rollbackText = rollbackText
        }
    }

    public var settings: [Setting]
    public var proposals: [Proposal]
    public var history: [Entry]
    /// Prochain changement possible ; nil : maintenant.
    public var nextAllowed: Date?
    public var unavailable: String?

    public init(settings: [Setting], proposals: [Proposal], history: [Entry], nextAllowed: Date?, unavailable: String?) {
        self.settings = settings
        self.proposals = proposals
        self.history = history
        self.nextAllowed = nextAllowed
        self.unavailable = unavailable
    }
}

/// Ligne de l'écran Configuration. Absente quand le moteur n'offre pas ces réglages (Gluciprote seule).
struct FrozenSettingsLink: View {
    let loop: any GlucoprotLoopBridge

    var body: some View {
        if let bridge = loop as? any FrozenSettingsBridge {
            Section {
                SettingsLink(title: "Réglages figés et propositions", symbol: "lock", color: Theme.neutral,
                             soft: Theme.neutralSoft, value: "") {
                    FrozenSettingsView(bridge: bridge)
                }
            }
        }
    }
}

/// Action en attente de confirmation.
struct FrozenSettingsAction: Identifiable, Equatable {
    enum Kind: Equatable { case apply, rollBack }
    var kind: Kind
    var id: UUID
    var text: String

    var title: String { kind == .apply ? "Appliquer ce réglage ?" : "Revenir à la valeur précédente ?" }
    var button: String { kind == .apply ? "Appliquer" : "Revenir en arrière" }
    /// Raison montrée par l'iPhone pendant l'identification.
    var reason: String {
        kind == .apply ? "Appliquer un réglage du moteur Gluciprote"
            : "Rétablir la valeur précédente d’un réglage du moteur Gluciprote"
    }

    static func apply(_ proposal: LoopFrozenSettings.Proposal) -> FrozenSettingsAction {
        FrozenSettingsAction(kind: .apply, id: proposal.id, text: proposal.confirmText)
    }

    static func rollBack(_ entry: LoopFrozenSettings.Entry) -> FrozenSettingsAction {
        FrozenSettingsAction(kind: .rollBack, id: entry.id, text: entry.rollbackText)
    }

    /// Exécute l'action confirmée et rend le message à afficher. Seul chemin de l'écran vers le moteur : sans
    /// identification réussie, le moteur n'est pas appelé et le message dit que rien n'a changé.
    @MainActor
    func run(on bridge: any FrozenSettingsBridge, history: [(date: Date, mgdl: Double)]) async -> String {
        if let refusal = await bridge.authenticateSettingChange(reason) { return refusal }
        switch kind {
        case .apply: return bridge.applySettingProposal(id, history: history)
        case .rollBack: return bridge.rollBackSetting(id, history: history)
        }
    }
}

struct FrozenSettingsView: View {
    let bridge: any FrozenSettingsBridge
    @Environment(Store.self) private var store
    @State private var data: LoopFrozenSettings?
    @State private var asked: FrozenSettingsAction?
    @State private var result: String?

    /// Jours de glycémies donnés au moteur : les 4 semaines comparées, plus un jour de marge.
    static let historyDays = 29.0

    var body: some View {
        List {
            if let data {
                if let unavailable = data.unavailable {
                    Section { Text(unavailable).foregroundStyle(Theme.danger) }
                }
                FrozenProposalsSection(proposals: data.proposals, nextAllowed: data.nextAllowed,
                                       apply: { asked = .apply($0) },
                                       dismiss: { bridge.dismissSettingProposal($0); reload() })
                FrozenValuesSection(settings: data.settings)
                FrozenHistorySection(entries: data.history, rollBack: { asked = .rollBack($0) })
            } else {
                Text("Les réglages du moteur ne sont pas disponibles ici.")
            }
        }
        .themedList()
        .navigationTitle("Réglages figés et propositions")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        // Un retour arrière automatique poste un message : l'écran ouvert se met à jour.
        .onReceive(NotificationCenter.default.publisher(for: AlertInbox.changed)) { _ in reload() }
        .alert(asked?.title ?? "", isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }),
               presenting: asked) { action in
            Button(action.button) { run(action) }
            Button("Annuler", role: .cancel) {}
        } message: { action in
            Text(action.text)
        }
        .alert("Réglages", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(result ?? "")
        }
    }

    private func reload() { data = bridge.frozenSettings() }

    private func run(_ action: FrozenSettingsAction) {
        let history = Self.history(store.glucoseReadings, now: .now)
        Task { @MainActor in
            result = await action.run(on: bridge, history: history)
            reload()
        }
    }

    /// Glycémies du capteur des 4 dernières semaines, pour la comparaison du septième jour. Les saisies au doigt
    /// et les valeurs non finies sont écartées.
    static func history(_ readings: [GlucoseReading], now: Date) -> [(date: Date, mgdl: Double)] {
        let start = now.addingTimeInterval(-historyDays * 86400)
        return readings
            .filter { $0.source.isSensor && $0.mgdl.isFinite && $0.date >= start && $0.date <= now }
            .map { (date: $0.date, mgdl: $0.mgdl) }
    }

    static func weeklyText(nextAllowed: Date?) -> String {
        "Un seul changement par semaine, surveillé pendant 7 jours."
            + (nextAllowed.map { " Prochain changement possible le \(dateTime($0))." } ?? "")
    }

    static func changedText(_ date: Date?) -> String {
        date.map { "Dernier changement le " + day($0) } ?? "Valeur d'origine"
    }

    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "fr_FR")))
    }

    static func dateTime(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).hour().minute().locale(Locale(identifier: "fr_FR")))
    }
}

private struct FrozenProposalsSection: View {
    let proposals: [LoopFrozenSettings.Proposal]
    let nextAllowed: Date?
    let apply: (LoopFrozenSettings.Proposal) -> Void
    let dismiss: (UUID) -> Void

    var body: some View {
        Section {
            if proposals.isEmpty { Text("Aucune proposition en attente.").foregroundStyle(.secondary) }
            ForEach(proposals) { proposal in
                VStack(alignment: .leading, spacing: 6) {
                    Text(proposal.label).font(.headline)
                    Text("\(proposal.from) → \(proposal.to)")
                    Text(proposal.reason).font(.subheadline)
                    Text(proposal.note).font(.caption).foregroundStyle(.secondary)
                    Text("Proposé le " + FrozenSettingsView.day(proposal.date)).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Appliquer") { apply(proposal) }
                            .buttonStyle(.borderedProminent)
                            .disabled(nextAllowed != nil)
                        Spacer()
                        Button("Écarter") { dismiss(proposal.id) }.buttonStyle(.bordered)
                    }
                }
            }
        } header: {
            Text("Liste d'attente")
        } footer: {
            Text(FrozenSettingsView.weeklyText(nextAllowed: nextAllowed))
        }
    }
}

private struct FrozenValuesSection: View {
    let settings: [LoopFrozenSettings.Setting]

    var body: some View {
        Section {
            ForEach(settings) { setting in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(setting.label)
                        Spacer()
                        Text(setting.value).fontWeight(.semibold)
                    }
                    Text(FrozenSettingsView.changedText(setting.changed)).font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Réglages figés")
        } footer: {
            Text("Ces valeurs sont celles du moteur Gluciprote. Le bilan quotidien ne les modifie jamais : il propose seulement.")
        }
    }
}

private struct FrozenHistorySection: View {
    let entries: [LoopFrozenSettings.Entry]
    let rollBack: (LoopFrozenSettings.Entry) -> Void

    var body: some View {
        Section {
            if entries.isEmpty { Text("Aucun changement enregistré.").foregroundStyle(.secondary) }
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.text)
                    Text(FrozenSettingsView.day(entry.date)).font(.caption).foregroundStyle(.secondary)
                    Text(entry.status).font(.caption).foregroundStyle(.secondary)
                    if entry.canRollBack {
                        Button("Revenir en arrière") { rollBack(entry) }.buttonStyle(.bordered)
                    }
                }
            }
        } header: {
            Text("Historique des changements")
        }
    }
}
