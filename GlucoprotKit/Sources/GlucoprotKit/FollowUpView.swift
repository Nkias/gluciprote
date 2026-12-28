import SwiftUI

/// « Suivi 14, 30 et 90 jours » (V106, lot HI) : lecture seule des mesures du capteur. L'écran décrit, il ne
/// conseille rien : chaque chiffre porte sa période, sa couverture et sa provenance.
struct FollowUpView: View {
    @Environment(Store.self) private var store
    @State private var results: [FollowUpStats] = []

    var body: some View {
        List {
            if results.isEmpty {
                Section { ProgressView() }
            } else {
                AnyView(FollowUpTableSection(periods: results, unit: store.settings.glucoseUnit))
            }
            ForEach(results, id: \.days) { stats in
                AnyView(FollowUpSection(stats: stats))
            }
            Section {
                Text("Les jours sont entiers et le jour en cours n’est pas compté. La couverture est la part du temps couverte par des mesures, chacune valant 5 minutes au plus. Une période est dite partielle quand cette part est inférieure à 70 %. Aucune valeur n’est estimée à la place d’une mesure absente. Les chiffres sont calculés comme ceux du tableau de bord et du rapport, avec la même cible : \(FollowUpTable.target(store.settings.glucoseUnit)).")
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
        }
        .themedList()
        .navigationTitle("Suivi 14, 30 et 90 jours")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let readings = store.glucoseReadings
            let suspect = store.settings.suspectIntervals
            results = await Task.detached(priority: .userInitiated) {
                FollowUpStats.periods.map {
                    FollowUpStats.make(days: $0, now: .now, calendar: .current, readings: readings, suspect: suspect)
                }
            }.value
        }
    }
}

/// Les trois périodes côte à côte. Une période partielle ou vide est nommée dans son titre de colonne.
struct FollowUpTableSection: View {
    let periods: [FollowUpStats]
    let unit: GlucoseUnit

    var body: some View {
        Section {
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("").gridColumnAlignment(.leading)
                    ForEach(periods, id: \.days) { stats in
                        Text(FollowUpTable.header(stats))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(stats.status == .sufficient ? Theme.muted : Theme.warning)
                            .multilineTextAlignment(.trailing)
                    }
                }
                ForEach(FollowUpTable.rows(periods, unit: unit), id: \.title) { row in
                    GridRow {
                        // Le titre garde sa largeur : quand la place manque, ce sont les cellules qui rétrécissent.
                        Text(row.title).font(.footnote).fixedSize()
                        ForEach(Array(row.cells.enumerated()), id: \.offset) { _, cell in
                            Text(cell).font(.footnote.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                        }
                    }
                }
            }
        } header: {
            Text("Les trois périodes côte à côte")
        } footer: {
            Text("Source : mesures du capteur enregistrées sur cet iPhone. Les dates, la couverture et la provenance de chaque période sont détaillées plus bas.")
        }
    }
}

/// Dates exactes, couverture et provenance d'une période.
struct FollowUpSection: View {
    let stats: FollowUpStats

    var body: some View {
        Section {
            Label(stats.statusText, systemImage: stats.status == .sufficient ? "checkmark.circle" : "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(stats.status == .sufficient ? Theme.good : Theme.warning)
            LabeledContent("Jours avec des mesures", value: "\(stats.daysWithData) sur \(stats.days)")
            LabeledContent("Mesures retenues", value: Self.count(stats.readingCount))
            LabeledContent("Interruptions de plus de 30 minutes", value: Self.count(stats.missing.count))
            if let provenance = stats.provenanceText {
                Text("Provenance : \(provenance).").font(.footnote).foregroundStyle(Theme.muted)
            }
            if let suspect = stats.suspectText {
                Text(suspect).font(.footnote).foregroundStyle(Theme.warning)
            }
        } header: {
            Text("\(stats.days) jours : du \(Self.day(stats.interval.start)) au \(Self.day(stats.interval.end.addingTimeInterval(-1)))")
        }
    }

    private static func count(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "fr_FR")))
    }

    private static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "fr_FR")))
    }
}
