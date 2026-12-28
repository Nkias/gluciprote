import SwiftUI

/// « Journal d’incidents » (V106, lot HI) : lecture seule. Il rassemble ce qui est déjà enregistré, n'interroge pas la
/// pompe et ne modifie aucune alarme. Chaque ligne dit sa source, sa date et ce qui manque.
struct IncidentsView: View {
    /// Lignes listées, les plus récentes.
    private static let shown = 200

    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    @State private var days = 14
    @State private var journal: Incidents.Journal?

    var body: some View {
        List {
            AnyView(periodSection)
            AnyView(missingSection)
            AnyView(listSection)
            AnyView(notesSection)
        }
        .themedList()
        .navigationTitle("Journal d’incidents")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: days) { await load() }
    }

    private func load() async {
        journal = nil
        let days = days
        let now = Date.now
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        var inputs = Incidents.Inputs()
        inputs.readings = store.glucoseReadings
        inputs.suspectIntervals = store.settings.suspectIntervals
        inputs.sensorFaultySince = loop?.sensorFaultySince
        let defaults = UserDefaults(suiteName: AppGroup.identifier)
        inputs.messages = AlertInbox.load(defaults)
        inputs.messagesUnreadable = Incidents.unreadable(defaults?.data(forKey: AlertInbox.listKey), loaded: inputs.messages.count)
        inputs.pilotHistory = loop?.pilotHistory(start: since, end: now) ?? []
        let url = MealStepJournal.defaultURL
        inputs.journal = await Task.detached(priority: .userInitiated) { Traceability.load(url) }.value
        inputs.loop = await loop?.careReportLoopData(from: since, to: now, detailedDays: [])
        guard !Task.isCancelled else { return }
        journal = Incidents.make(inputs, days: days, now: now)
    }

    private var periodSection: some View {
        Section {
            Picker("Période", selection: $days) {
                ForEach(FollowUpStats.periods, id: \.self) { Text("\($0) jours").tag($0) }
            }
            .pickerStyle(.segmented)
        } footer: {
            Text("Ce journal rassemble ce qui est déjà enregistré sur cet iPhone, jusqu’à maintenant. Il n’interroge pas la pompe et ne change aucune alarme. Une absence de ligne ne prouve pas qu’il ne s’est rien passé.")
        }
    }

    @ViewBuilder private var missingSection: some View {
        if let journal, !(journal.missing.isEmpty && journal.loopLimits.isEmpty) {
            Section {
                ForEach(journal.missing, id: \.self) { line in
                    Label(line, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warning)
                }
                ForEach(journal.loopLimits, id: \.self) { line in
                    Text("Limite annoncée par Loop : \(line)").font(.footnote)
                }
            } header: {
                Text("Ce qui manque à ce journal")
            }
        }
    }

    private var listSection: some View {
        Section {
            if let journal {
                if journal.incidents.isEmpty { Text("Aucune ligne enregistrée sur la période.") }
                ForEach(journal.incidents.prefix(Self.shown)) { IncidentRow(incident: $0) }
                if journal.incidents.count > Self.shown {
                    Text(DataQualityView.older(journal.incidents.count - Self.shown, one: "ligne plus ancienne n’est pas listée",
                                               many: "lignes plus anciennes ne sont pas listées"))
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
            } else {
                ProgressView()
            }
        } header: {
            Text("Chronologie, la plus récente d’abord")
        }
    }

    @ViewBuilder private var notesSection: some View {
        if let journal, !journal.notes.isEmpty {
            Section {
                ForEach(journal.notes) { note in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.category.label).font(.caption).foregroundStyle(Theme.muted)
                        Text(note.text).font(.subheadline)
                        Text("Source : \(note.source).").font(.caption).foregroundStyle(Theme.muted)
                    }
                }
            } header: {
                Text("Lignes que Loop donne en texte")
            } footer: {
                Text("La date de ces lignes est celle que Loop a écrite dans le texte. Elle n’existe pas séparément : elle n’est pas déduite et ces lignes ne sont pas classées dans la chronologie.")
            }
        }
    }
}

struct IncidentRow: View {
    let incident: Incident

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(incident.category.label) · \(Self.when(incident))").font(.caption).foregroundStyle(Theme.muted)
            Text(incident.title).font(.subheadline)
            Text("Source : \(incident.source). \(incident.missing)").font(.caption).foregroundStyle(Theme.muted)
        }
    }

    /// La date de la ligne : un instant, une période ou une période qui dure encore.
    static func when(_ incident: Incident) -> String {
        let start = DataQualityView.moment(incident.date)
        let since = incident.startsBeforeWindow ? "Depuis le \(start) au moins" : "Depuis le \(start)"
        if incident.ongoing { return "\(since), toujours en cours" }
        guard let end = incident.end else { return "Le \(start)" }
        return incident.startsBeforeWindow ? "\(since), jusqu’au \(DataQualityView.moment(end))"
                                           : "Du \(start) au \(DataQualityView.moment(end))"
    }
}
