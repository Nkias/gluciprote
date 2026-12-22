// Bloc « Bilan » du Dashboard : temps dans la cible (barre des 5 zones), moyenne, hypos, GMI, insuline, glucides et
// repas de la période choisie. Valeur inconnue : « — », jamais 0.
import SwiftUI

struct DashboardSummarySection: View {
    @Environment(Store.self) private var store
    let period: DashboardPeriod
    let deliveries: [InsulinDelivery]
    let now: Date

    private static let dash = "—"
    /// Couleurs des 5 zones, dans l'ordre de `MedicalExport.zones` : < 54, 54 à 70, 70 à 180, 180 à 250, > 250.
    private static let zoneColors: [Color] = [Theme.danger, Theme.warning, Theme.good, Theme.warning, Theme.danger]

    private var settings: Settings { store.settings }
    private var summary: DashboardSummary {
        DashboardSummary.make(period: period, now: now, calendar: .current, glucose: store.glucoseReadings,
                              deliveries: deliveries, meals: store.meals, settings: settings)
    }

    var body: some View {
        let summary = summary
        Section {
            rangeRow(summary)
            HStack(spacing: 8) {
                StatTile(title: "Moyenne", value: summary.meanMgdl.map { ($0 * settings.glucoseUnit.fromMgdl).fr(settings.glucoseUnit.fractionDigits) } ?? Self.dash,
                         detail: settings.glucoseUnit.label, foreground: Theme.neutral, background: Theme.neutralSoft)
                StatTile(title: "Hypos", value: summary.hypoCount.map { "\($0)" } ?? Self.dash,
                         foreground: Theme.neutral, background: Theme.neutralSoft)
                StatTile(title: "GMI", value: summary.gmi.map { "\($0.fr(1)) %" } ?? Self.dash,
                         detail: "dès \(DashboardSummary.gmiMinimumDays) j", foreground: Theme.neutral, background: Theme.neutralSoft)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            insulinRow(summary.insulin)
            LabeledContent("Glucides saisis", value: summary.carbs.map { "\($0.fr(0)) g" } ?? Self.dash)
            LabeledContent("Repas saisis", value: "\(summary.mealCount)")
        } header: {
            Text("Bilan · \(period.label)")
        } footer: {
            if let notice = settings.suspectNotice(in: period.interval(now: now, calendar: .current)) {
                Text(notice)
            }
        }
    }

    // MARK: Temps dans la cible

    private func rangeRow(_ summary: DashboardSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Temps dans la cible")
                Spacer()
                Text(summary.timeInRange.map { "\($0.fr(0)) %" } ?? Self.dash).font(.title3.bold())
            }
            zonesBar(summary.zones)
        }
    }

    /// Barre des 5 zones ; grise et vide sans mesure.
    private func zonesBar(_ zones: [Double]?) -> some View {
        GeometryReader { proxy in
            HStack(spacing: 1) {
                if let zones {
                    ForEach(zones.indices, id: \.self) { index in
                        Self.zoneColors[index % Self.zoneColors.count]
                            .frame(width: max(0, proxy.size.width * zones[index] / 100))
                    }
                } else {
                    Theme.neutralSoft
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 12)
    }

    // MARK: Insuline

    @ViewBuilder
    private func insulinRow(_ insulin: DashboardSummary.Insulin?) -> some View {
        let title = period == .day ? "Insuline (total du jour)" : "Insuline (moyenne par jour)"
        LabeledContent(title, value: insulin.map { "\($0.units.fr(1)) U" } ?? Self.dash)
        LabeledContent("Part bolus / basale") {
            Text(insulin.map { "\($0.bolusShare.fr(0)) % / " + ($0.basalShare.map { "\($0.fr(0)) %" } ?? Self.dash) } ?? Self.dash)
        }
    }
}
