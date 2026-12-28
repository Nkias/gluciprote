import SwiftUI

/// « Bilans médicaux » (V106, lot HI). L'écran décrit, il n'interprète rien. Rien n'est envoyé : le rapport ne sort
/// de l'application que par un partage demandé ici.
struct MedicalFollowUpView: View {
    /// Bilans de la chronologie affichés, les plus récents.
    private static let shownChronology = 12

    @Environment(Store.self) private var store
    @State private var inputs = MedicalFollowUp.Inputs()
    @State private var entries: [MedicalEntry] = []
    @State private var chronology: [MedicalFollowUp.ChronologyRow]?
    /// Vrai : le fichier des bilans existe mais n'a pas pu être lu. Rien n'est alors écrit ni exporté.
    @State private var unreadable = false
    @State private var problem: String?
    @State private var export: URL?
    @State private var preparing = false
    @State private var withdrawing: MedicalEntry?

    var body: some View {
        List {
            if unreadable {
                Section {
                    Label("Le fichier des bilans est illisible. Il est laissé intact : aucune saisie n’est affichée, enregistrée ou exportée.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                }
            }
            if let problem {
                Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning) }
            }
            AnyView(actionsSection)
            ForEach(MedicalFollowUp.blocks(inputs), id: \.title) { block in
                AnyView(MedicalBlockSection(block: block))
            }
            AnyView(chronologySection)
            AnyView(entriesSection)
        }
        .themedList()
        .navigationTitle("Bilans médicaux")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .confirmationDialog("Retirer cette saisie ?", isPresented: withdrawDialog, titleVisibility: .visible,
                            presenting: withdrawing) { entry in
            Button("Retirer", role: .destructive) { withdraw(entry) }
        } message: { _ in
            Text("Elle ne sera plus affichée ni reprise dans le rapport. Elle reste dans le fichier de l’iPhone, avec la date du retrait.")
        }
    }

    private var withdrawDialog: Binding<Bool> {
        Binding(get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } })
    }

    private func load() async {
        export = nil
        do {
            entries = MedicalRecords.active(try MedicalRecords.load())
            unreadable = false
        } catch {
            entries = []
            unreadable = true
        }
        let gathered = MedicalFollowUp.Inputs(entries: entries, lipids: store.lipidResults, weights: store.weights,
                                              vitals: VitalsCache.load().days, readings: store.glucoseReadings,
                                              suspect: store.settings.suspectIntervals)
        inputs = gathered
        let limit = Self.shownChronology
        chronology = await Task.detached(priority: .userInitiated) {
            MedicalFollowUp.chronology(gathered, calendar: .current, limit: limit)
        }.value
    }

    private var actionsSection: some View {
        Section {
            NavigationLink("Ajouter un bilan") { MedicalEntryForm() }
                .disabled(unreadable)
            if let export {
                ShareLink("Partager le rapport", item: export)
            } else if preparing {
                ProgressView()
            } else {
                Button("Préparer le rapport pour l’équipe soignante") { Task { await prepare() } }
                    .disabled(unreadable)
            }
        } footer: {
            Text("Le rapport contient des données de santé. Il n’est transmis à personne sans ton partage.")
        }
    }

    private func prepare() async {
        preparing = true
        defer { preparing = false }
        let gathered = inputs
        let unit = store.settings.glucoseUnit
        let text = await Task.detached(priority: .userInitiated) {
            MedicalFollowUp.report(gathered, unit: unit, now: .now, calendar: .current)
        }.value
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Gluciprote-bilans-medicaux.txt")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            export = url
            problem = nil
        } catch {
            problem = "Le rapport n’a pas pu être préparé."
        }
    }

    private var chronologySection: some View {
        Section {
            if let chronology {
                if chronology.isEmpty { Text("Aucun bilan de laboratoire enregistré.").foregroundStyle(Theme.muted) }
                ForEach(Array(chronology.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(MedicalFollowUp.day(row.date, .current)) : \(row.title)").font(.subheadline)
                        Text(MedicalFollowUp.context(row.stats, unit: store.settings.glucoseUnit, calendar: .current))
                            .font(.caption).foregroundStyle(row.stats.status == .sufficient ? Theme.muted : Theme.warning)
                    }
                }
            } else {
                ProgressView()
            }
        } header: {
            Text("Chronologie et périodes glycémiques")
        } footer: {
            Text("Chaque bilan est placé à côté des mesures du capteur des \(MedicalFollowUp.contextDays) jours entiers qui le précèdent. Aucun lien de cause à effet n’en est déduit. Les \(Self.shownChronology) bilans les plus récents sont affichés, le rapport les reprend tous.")
        }
    }

    private var entriesSection: some View {
        Section {
            if entries.isEmpty { Text("Aucune saisie.").foregroundStyle(Theme.muted) }
            ForEach(entries.sorted { $0.date > $1.date }) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(entry.kind.label) : \(entry.display)")
                    Text("Bilan du \(MedicalFollowUp.day(entry.date, .current)), saisi le \(MedicalFollowUp.day(entry.recordedAt, .current)). Source : \(entry.sourceText).")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                .swipeActions {
                    Button("Retirer", role: .destructive) { withdrawing = entry }
                }
            }
        } header: {
            Text("Mes saisies")
        } footer: {
            if !entries.isEmpty { Text("Balaie une saisie vers la gauche pour la retirer.") }
        }
    }

    private func withdraw(_ entry: MedicalEntry) {
        do {
            try MedicalRecords.withdraw(entry.id, at: .now)
            problem = nil
        } catch {
            problem = "Le retrait a échoué : la saisie est toujours là."
        }
        Task { await load() }
    }
}

struct MedicalBlockSection: View {
    private static let shown = 3
    let block: MedicalFollowUp.Block

    var body: some View {
        Section(block.title) {
            if block.rows.isEmpty { Text("Aucune valeur enregistrée.").foregroundStyle(Theme.muted) }
            if block.mixedUnits {
                Text("Unités différentes selon les lignes : aucune conversion n’est faite.")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
            ForEach(Array(block.rows.prefix(Self.shown).enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.value)
                    Text("\(MedicalFollowUp.day(row.date, .current)). Source : \(row.source).")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
            }
            if block.rows.count > Self.shown {
                Text(DataQualityView.older(block.rows.count - Self.shown, one: "valeur plus ancienne n’est pas affichée ici",
                                           many: "valeurs plus anciennes ne sont pas affichées ici"))
                    .font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }
}
