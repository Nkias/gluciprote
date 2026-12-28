import SwiftUI

/// « Traçabilité des heures » (V106, lot HI) : lecture seule. Chaque heure dit ce qu'elle désigne. Une heure que
/// l'application n'enregistre pas est écrite « non enregistrée », jamais déduite d'une autre.
struct TraceabilityView: View {
    /// Lignes listées, les plus récentes.
    private static let shownMeals = 30
    private static let shownFailures = 20
    private static let shownRevisions = 20
    /// Jours relus pour les révisions des réglages.
    private static let revisionDays = 30

    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    @State private var families: [Traceability.Family] = []
    @State private var meals: [Traceability.MealTrace] = []
    @State private var summary: Traceability.MealSummary?
    @State private var journal: Traceability.JournalState?
    @State private var revisions: [Traceability.Revision]?
    @State private var revisionsLoaded = false
    @State private var export = Traceability.ExportState(lastSuccess: nil, late: false)

    var body: some View {
        List {
            AnyView(measuresSection)
            AnyView(mealsSection)
            AnyView(recentMealsSection)
            AnyView(versionsSection)
            AnyView(failuresSection)
        }
        .themedList()
        .navigationTitle("Traçabilité des heures")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        let now = Date.now
        families = Traceability.measures(store.glucoseReadings, now: now)
        export = Traceability.export(lastSuccess: ExportReminder.lastSuccess(), now: now)
        let url = MealStepJournal.defaultURL
        let state = await Task.detached(priority: .userInitiated) { Traceability.load(url) }.value
        var read = Traceability.Journal()
        if case .read(let value) = state { read = value }
        let traces = Traceability.meals(store.meals, journal: read,
                                        since: now.addingTimeInterval(-Double(Traceability.mealDays) * 86_400))
        summary = Traceability.summary(traces)
        meals = Array(traces.prefix(Self.shownMeals))
        journal = state
        let start = now.addingTimeInterval(-Double(Self.revisionDays) * 86_400)
        let changes = await loop?.careReportLoopData(from: start, to: now, detailedDays: [])?.settingsChanges
        revisions = changes.map(Traceability.revisions)
        revisionsLoaded = true
    }

    private var measuresSection: some View {
        Section {
            ForEach(families) { family in
                VStack(alignment: .leading, spacing: 2) {
                    LabeledContent(family.title, value: family.status.label)
                    ForEach(family.stamps, id: \.role) { stamp in
                        Text("\(stamp.role) : \(Self.text(stamp.time))").font(.caption).foregroundStyle(Theme.muted)
                    }
                }
            }
        } header: {
            Text("Mesures")
        } footer: {
            Text("L’heure de mesure est celle que donne le capteur ou la personne. L’heure à laquelle Gluciprote reçoit une mesure n’est pas enregistrée.")
        }
    }

    private var mealsSection: some View {
        Section {
            if let summary {
                LabeledContent("Repas déclarés", value: "\(summary.total)")
                LabeledContent("Avec heure de saisie enregistrée", value: "\(summary.withEntryTime)")
                LabeledContent("Sans heure de saisie", value: "\(summary.withoutEntryTime)")
                LabeledContent("Heure de modification", value: Self.text(.notRecorded))
                if journal == .unreadable {
                    Label("Le journal des étapes du repas est illisible : les heures de saisie n’ont pas pu être lues.",
                          systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Theme.warning)
                }
                if summary.incomplete > 0 {
                    Label(Traceability.incompleteText(summary.incomplete), systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Theme.warning)
                }
            } else {
                ProgressView()
            }
        } header: {
            Text("Repas déclarés sur \(Traceability.mealDays) jours")
        } footer: {
            Text("L’heure déclarée est celle du repas. L’heure de saisie est notée seulement par l’écran Repas, au moment de l’enregistrement. Une heure absente n’est jamais déduite d’une autre.")
        }
    }

    private var recentMealsSection: some View {
        Section {
            if summary != nil, meals.isEmpty { Text("Aucun repas déclaré sur \(Traceability.mealDays) jours.") }
            ForEach(meals) { meal in
                VStack(alignment: .leading, spacing: 2) {
                    LabeledContent("Heure déclarée", value: DataQualityView.moment(meal.declared))
                    Text("Heure de saisie : \(entryText(meal))").font(.caption).foregroundStyle(Theme.muted)
                    if !meal.complete {
                        Text("Saisie antérieure au début des saisies complètes : données incomplètes.")
                            .font(.caption).foregroundStyle(Theme.warning)
                    }
                }
            }
        } header: {
            Text("Derniers repas (statut : déclaré)")
        }
    }

    private func entryText(_ meal: Traceability.MealTrace) -> String {
        if let entered = meal.entered { return DataQualityView.moment(entered) }
        return journal == .unreadable ? "journal illisible" : Self.text(.notRecorded)
    }

    private var versionsSection: some View {
        Section {
            LabeledContent("Version de l’application", value: version)
            LabeledContent("Version au moment de chaque saisie", value: Self.text(.notRecorded))
            if let revisions {
                if revisions.isEmpty {
                    Text("Aucune révision des réglages n’est notée par Loop sur \(Self.revisionDays) jours.").font(.footnote)
                }
                ForEach(revisions.prefix(Self.shownRevisions)) { revision in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(revision.text).font(.footnote)
                        Text("Révision enregistrée par Loop le \(DataQualityView.moment(revision.date))")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                if revisions.count > Self.shownRevisions {
                    Text(DataQualityView.older(revisions.count - Self.shownRevisions, one: "révision plus ancienne n’est pas listée",
                                               many: "révisions plus anciennes ne sont pas listées"))
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
            } else if revisionsLoaded {
                Text("Révisions des réglages : indisponibles, Loop ne les donne pas.").font(.footnote)
            } else {
                ProgressView()
            }
        } header: {
            Text("Versions et révisions des réglages")
        } footer: {
            Text("Les révisions sont les changements de réglages enregistrés par Loop sur \(Self.revisionDays) jours (statut : déclaré). Les versions des réglages de l’algorithme et l’historique de leurs corrections se lisent dans l’écran Fantôme : ils ne sont pas repris ici.")
        }
    }

    private var version: String {
        if let version = loop?.fullBackup?.loopVersion { return version }
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return "indisponible" }
        return (info?["CFBundleVersion"] as? String).map { "\(short) (\($0))" } ?? short
    }

    private var failuresSection: some View {
        Section {
            if let error = store.saveError {
                Label("Le dernier enregistrement du fichier de données a échoué : \(error)",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning)
            } else {
                Text("Fichier de données : aucun échec d’enregistrement en cours.")
            }
            AnyView(exportRow)
            AnyView(journalRows)
        } header: {
            Text("Échecs d’enregistrement et sauvegarde")
        } footer: {
            Text("Pour l’export vers le Mac, l’application ne garde que la date du dernier succès : un export qui échoue ne laisse pas de trace.")
        }
    }

    @ViewBuilder private var exportRow: some View {
        if let last = export.lastSuccess {
            if export.late {
                Label("Dernier export réussi vers le Mac : \(DataQualityView.moment(last)). Plus de 3 mois sont passés depuis.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warning)
            } else {
                LabeledContent("Dernier export réussi vers le Mac", value: DataQualityView.moment(last))
            }
        } else {
            Label("Aucun export réussi vers le Mac n’est enregistré sur cet iPhone.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(Theme.warning)
        }
    }

    @ViewBuilder private var journalRows: some View {
        switch journal {
        case nil:
            ProgressView()
        case .missing:
            Text("Le journal des étapes du repas n’existe pas encore sur cet iPhone : aucun enregistrement interrompu n’y est noté.")
                .font(.footnote)
        case .unreadable:
            Label("Le journal des étapes du repas est illisible : les enregistrements interrompus ne peuvent pas être listés.",
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(Theme.warning)
        case .read(let read):
            if read.failures.isEmpty {
                Text("Aucun enregistrement de repas interrompu n’est noté dans le journal.").font(.footnote)
            }
            ForEach(Array(read.failures.suffix(Self.shownFailures).reversed().enumerated()), id: \.offset) { _, failure in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Enregistrement interrompu le \(DataQualityView.moment(failure.date))")
                        .font(.caption).foregroundStyle(Theme.muted)
                    Text(failure.text).font(.footnote)
                }
            }
            if read.failures.count > Self.shownFailures {
                Text(DataQualityView.older(read.failures.count - Self.shownFailures,
                                           one: "enregistrement interrompu plus ancien n’est pas listé",
                                           many: "enregistrements interrompus plus anciens ne sont pas listés"))
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
            if read.unreadableLines > 0 {
                Label("Lignes illisibles dans le journal : \(read.unreadableLines).", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Theme.warning)
            }
        }
    }

    static func text(_ time: Traceability.Time) -> String {
        switch time {
        case .at(let date): DataQualityView.moment(date)
        case .unavailable: "indisponible"
        case .notRecorded: "non enregistrée"
        }
    }
}
