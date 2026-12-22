// Suivi : cœur (sorti de TrendsView.swift).
import Charts
import SwiftUI

// MARK: - Cœur

/// Pouls lu directement dans Santé : une journée (moyenne par 5 min) ou 7 jours (par 30 min), cœur au repos moyen en
/// pointillé, séances en vert. Seulement avec une montre (mesures du cœur des 30 derniers jours) et « Lire l'activité »
/// activé : sans montre, rien du tout. N'entre dans aucun calcul.
struct HeartTrend: View {
    @Environment(Store.self) private var store
    @Environment(HealthSync.self) private var health: HealthSync?
    @Environment(\.scenePhase) private var scenePhase
    @State private var period = Period.day
    @State private var anchor = Date.now
    @State private var curve: (points: [StatBucket], resting: Double?) = ([], nil)
    @State private var workouts: [Workout] = []
    @State private var loaded = false

    enum Period: String, CaseIterable, Identifiable {
        case day, week

        var id: String { rawValue }

        var label: String {
            switch self {
            case .day: "24 h"
            case .week: "7 jours"
            }
        }

        var component: Calendar.Component {
            switch self {
            case .day: .day
            case .week: .weekOfYear
            }
        }

        /// Tranche de la moyenne : 5 min sur un jour, 30 min sur 7 jours (assez fin, et une courbe lisible).
        var minutes: Int { self == .day ? 5 : 30 }
    }

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        calendar.dateInterval(of: period.component, for: anchor) ?? DateInterval(start: anchor, duration: 0)
    }

    private var title: String {
        switch period {
        case .day:
            return anchor.formatted(.dateTime.weekday(.wide).day().month(.wide).year()).capitalized
        case .week:
            let last = interval.end.addingTimeInterval(-1)
            return "\(interval.start.formatted(.dateTime.day().month(.abbreviated))) – \(last.formatted(.dateTime.day().month(.abbreviated).year()))"
        }
    }

    private var hasWatch: Bool {
        let present = HealthVitals.shared.present(settings: store.settings)
        return !present.isDisjoint(with: [.restingHeartRate, .nightHeartRate, .heartRateVariability])
    }

    var body: some View {
        if store.settings.readEnabled && hasWatch {
            Section {
                PeriodNavigator(
                    period: $period,
                    label: \.label,
                    title: title,
                    canGoForward: !interval.contains(.now),
                    move: { anchor = calendar.date(byAdding: period.component, value: $0, to: anchor) ?? anchor }
                )
                if let caption = HeartCurve.caption(points: curve.points, resting: curve.resting) {
                    chart
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                } else if loaded {
                    Text(period == .day ? "Pas de pouls enregistré ce jour-là." : "Pas de pouls enregistré cette semaine.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                TrendExportHeader(rubric: .heart) {
                    TrendExportContent(
                        periodLabel: title, days: period == .day ? 1 : 7,
                        chart: AnyView(VStack(alignment: .leading, spacing: 8) {
                            chart
                            if let caption = HeartCurve.caption(points: curve.points, resting: curve.resting) {
                                Text(caption).font(.caption)
                            }
                        }),
                        table: TrendTable(headers: ["Début", "Pouls moyen (bpm)", "Minimum", "Maximum"],
                                          rows: curve.points.map {
                                              [TrendCSV.stamp($0.start), $0.average.fr(0), $0.minimum?.fr(0) ?? "", $0.maximum?.fr(0) ?? ""]
                                          }))
                } title: {
                    Label {
                        Text("Cœur")
                    } icon: {
                        Image(systemName: "waveform.path.ecg").foregroundStyle(Theme.danger)
                    }
                }
            } footer: {
                Text("Pouls de la montre, lu dans Santé. Pointillé : cœur au repos\(period == .week ? " moyen de la semaine" : ""). Vert : séances de sport.")
            }
            // Relue au changement de période, au retour dans l'app et quand l'autorisation vient d'être demandée.
            .task(id: ReloadKey(start: interval.start, minutes: period.minutes, active: scenePhase == .active,
                                requests: health?.accessRequests ?? 0)) {
                // État d'iOS plutôt que `scenePhase` : dans Loop, l'écran ne voit pas toujours le premier plan.
                guard UIApplication.shared.applicationState != .background else { return }
                let shown = interval
                let newCurve = await HealthVitals.shared.heartCurve(in: shown, every: period.minutes)
                let newWorkouts = newCurve.points.isEmpty ? [] : Self.clipped(await HealthActivity().workouts(in: shown), to: shown)
                // Lecture complète puis une seule affectation : une période quittée entre-temps n'écrase rien.
                guard !Task.isCancelled else { return }
                curve = newCurve
                workouts = newWorkouts
                loaded = true
            }
        }
    }

    /// Séances gardées dans les bornes de la période affichée.
    private static func clipped(_ workouts: [Workout], to interval: DateInterval) -> [Workout] {
        workouts.compactMap { workout in
            let start = max(workout.start, interval.start), end = min(workout.end, interval.end)
            guard start < end else { return nil }
            var part = workout
            part.start = start
            part.end = end
            return part
        }
    }

    private var chart: some View {
        Chart {
            ForEach(workouts) { workout in
                RectangleMark(xStart: .value("Début", workout.start), xEnd: .value("Fin", workout.end))
                    .foregroundStyle(Theme.good.opacity(0.12))
            }
            // Une série par tronçon : pas de trait sur les heures sans mesure (2 h sur 7 jours, la tranche y est de 30 min).
            let gap: TimeInterval = period == .day ? 30 * 60 : 2 * 3600
            ForEach(Array(HeartCurve.segments(points: curve.points, maxGap: gap).enumerated()), id: \.offset) { index, segment in
                ForEach(segment, id: \.start) { point in
                    LineMark(x: .value("Heure", point.start), y: .value("bpm", point.average),
                             series: .value("Tronçon", index))
                        .foregroundStyle(Theme.danger)
                        .interpolationMethod(.monotone)
                    // Un tronçon d'un seul point n'a pas de trait : on le marque d'un point.
                    if segment.count == 1 {
                        PointMark(x: .value("Heure", point.start), y: .value("bpm", point.average))
                            .symbolSize(12)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            if let resting = curve.resting {
                RuleMark(y: .value("Repos", resting))
                    .foregroundStyle(Theme.muted)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
        }
        .chartXScale(domain: interval.start...interval.end)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis {
            if period == .day {
                AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour())
                }
            } else {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.weekday(.narrow))
                }
            }
        }
        .frame(height: 160)
    }

    private struct ReloadKey: Equatable {
        var start: Date
        var minutes: Int
        var active: Bool
        var requests: Int
    }
}
