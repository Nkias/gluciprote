import SwiftUI

/// « Qualité et provenance des données » (V106, lot HI) : lecture seule. Chaque valeur dit ce qu'elle est
/// (observée, saisie, calculée par Loop, prévue ou indisponible), son heure et d'où elle vient.
struct DataQualityView: View {
    /// Périodes manquantes listées, les plus récentes.
    private static let shownGaps = 20

    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    @State private var values: [SourcedValue] = []
    @State private var insulin: SourcedValue?
    @State private var forecast: [SourcedValue] = []
    @State private var gaps: [DataQuality.Gap]?
    @State private var suspect: [DateInterval] = []

    var body: some View {
        List {
            AnyView(valuesSection)
            AnyView(insulinSection)
            AnyView(gapsSection)
            AnyView(suspectSection)
        }
        .themedList()
        .navigationTitle("Qualité des données")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        let readings = store.glucoseReadings
        let marked = store.settings.suspectIntervals
        let asked = Date.now
        let onBoard = await loop?.insulinOnBoard()
        let now = Date.now
        values = [DataQuality.lastSensor(readings, now: now, suspect: marked), DataQuality.lastFinger(readings, now: now)]
        insulin = DataQuality.insulinOnBoard(onBoard, askedAt: asked)
        forecast = DataQuality.forecast(LoopForecastLog.curve(), now: now)
        suspect = DataQuality.suspect(marked, now: now)
        gaps = await Task.detached(priority: .userInitiated) { DataQuality.gaps(readings, now: now) }.value
    }

    private var valuesSection: some View {
        Section {
            ForEach(values) { SourcedValueRow(item: $0, unit: store.settings.glucoseUnit) }
        } header: {
            Text("Dernières glycémies")
        } footer: {
            Text("Une valeur absente est écrite « indisponible ». Aucune valeur estimée ne la remplace.")
        }
    }

    /// Insuline active : la valeur de Loop, puis sa prévision de glycémie, nommée comme prévision.
    private var insulinSection: some View {
        Section {
            if let insulin { SourcedValueRow(item: insulin, unit: nil) }
            ForEach(forecast) { SourcedValueRow(item: $0, unit: store.settings.glucoseUnit) }
        } header: {
            Text("Insuline active et prévision de Loop")
        } footer: {
            Text("L’insuline active est celle que Loop calcule. Les trois lignes suivantes sont la glycémie que Loop prévoit : ce sont des prévisions et non des mesures. Elles ne sont pas garanties.")
        }
    }

    private var gapsSection: some View {
        Section {
            if let gaps {
                if gaps.isEmpty {
                    Text("Aucune période de plus de 30 minutes sans mesure.")
                }
                ForEach(gaps.prefix(Self.shownGaps)) { gap in
                    Text(Self.text(gap)).font(.footnote)
                        .foregroundStyle(gap.ongoing ? Theme.warning : Color.primary)
                }
                if gaps.count > Self.shownGaps {
                    Text(Self.older(gaps.count - Self.shownGaps, one: "période plus ancienne n’est pas listée",
                                    many: "périodes plus anciennes ne sont pas listées"))
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
            } else {
                ProgressView()
            }
        } header: {
            Text("Périodes sans mesure sur les \(DataQuality.gapDays) derniers jours")
        } footer: {
            Text("Source : mesures du capteur enregistrées sur cet iPhone. La cause d’une interruption n’est pas enregistrée.")
        }
    }

    private var suspectSection: some View {
        Section {
            if suspect.isEmpty { Text("Aucune période marquée sur les \(DataQuality.gapDays) derniers jours.") }
            ForEach(suspect, id: \.start) { interval in
                Text("Du \(Self.moment(interval.start)) au \(Self.moment(interval.end))").font(.footnote)
            }
        } header: {
            Text("Capteur jugé suspect")
        } footer: {
            Text("Ces périodes sont déclarées dans Gluciprote. Leurs mesures existent, mais elles sont écartées des statistiques et des rapports.")
        }
    }

    static func text(_ gap: DataQuality.Gap) -> String {
        let since = gap.startsBeforeWindow ? "Depuis le \(moment(gap.start)) au moins" : "Depuis le \(moment(gap.start))"
        if gap.ongoing { return "\(since), aucune mesure à cette heure" }
        return gap.startsBeforeWindow ? "\(since), jusqu’au \(moment(gap.end))"
                                      : "Du \(moment(gap.start)) au \(moment(gap.end))"
    }

    /// « 1 période plus ancienne n’est pas listée. » ou « 3 périodes plus anciennes ne sont pas listées. »
    static func older(_ count: Int, one: String, many: String) -> String {
        count == 1 ? "1 \(one)." : "\(count) \(many)."
    }

    static func moment(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Locale(identifier: "fr_FR")))
    }
}

struct SourcedValueRow: View {
    let item: SourcedValue
    /// nil : la valeur est en unités d'insuline.
    let unit: GlucoseUnit?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(item.title, value: text)
            Text(caption).font(.caption).foregroundStyle(Theme.muted)
        }
    }

    /// Statut, provenance, puis l'heure avec ce qu'elle désigne.
    private var caption: String {
        var parts = [item.status.label, item.source]
        if let date = item.date {
            parts.append("\(item.dateRole.isEmpty ? "Heure :" : item.dateRole) \(DataQualityView.moment(date))")
        }
        return parts.joined(separator: " · ")
    }

    private var text: String {
        guard let value = item.value else { return "indisponible" }
        guard let unit else { return "\(value.fr(2)) U" }
        return "\((value * unit.fromMgdl).fr(unit.fractionDigits)) \(unit.label)"
    }
}
