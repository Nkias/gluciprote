// Bloc « En ce moment » du Dashboard : glycémie, insuline et glucides actifs, dernière injection, basale, état de la
// boucle et des appareils, carte « À vérifier ». Ne dépend pas de la période. Valeur inconnue : « — ».
import SwiftUI

struct DashboardNowSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    let live: DashboardLive

    private static let dash = "—"
    /// Titres des cartes : en gras, un cran plus grands que le défaut.
    private static let tileTitleFont = Font.subheadline.bold()
    /// Mesure au plus de cet âge pour être « la glycémie actuelle ».
    private static let freshReading: TimeInterval = 20 * 60
    /// Écart maximal entre l'injection et la mesure retenue pour « la glycémie à cette heure ».
    private static let injectionReadingWindow: TimeInterval = 15 * 60

    private var settings: Settings { store.settings }
    private var unit: GlucoseUnit { settings.glucoseUnit }
    private var sensor: [GlucoseReading] {
        store.glucoseReadings.filter { $0.source.isSensor && $0.date <= live.now }.sorted { $0.date < $1.date }
    }
    private var issues: [DeviceIssue] { live.device.map { DeviceCheck.issues(snapshot: $0, now: live.now) } ?? [] }
    private var lastBolus: InsulinDelivery? {
        live.recentDeliveries.filter { $0.kind == .bolus && $0.units > 0 }.max { $0.start < $1.start }
    }

    var body: some View {
        Section {
            glucoseRow
            if let card = loop?.splitBolusCard(now: live.now) {
                card.listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            }
            if let card = loop?.reducedDoseCard(now: live.now) {
                card.listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            }
            pair(insulinTile, carbsTile)
            pair(injectionTile, injectionModeTile)
            pair(basalTile, basalModeTile)
            loopLine
        } header: {
            Text("En ce moment")
        }
        if !issues.isEmpty { checkSection }
    }

    // MARK: Glycémie

    private var glucoseRow: some View {
        let last = sensor.last.flatMap { live.now.timeIntervalSince($0.date) <= Self.freshReading ? $0 : nil }
        let band = Self.glucoseBand(value: last.map { $0.value(in: unit) }, low: settings.rangeLow, high: settings.rangeHigh)
        let subdued = band == nil ? Color.secondary : Color.white
        return HStack(alignment: .top) {
            glucoseLeft(last, subdued: subdued)
            Spacer()
            dayRangeRight(subdued: subdued)
        }
        .foregroundStyle(band == nil ? Color.primary : Color.white)
        .padding(band == nil ? 0 : 10)
        .background(band.map { Self.bandColor($0) } ?? Color.clear, in: RoundedRectangle(cornerRadius: 12))
    }

    /// À gauche : le chiffre et l'unité, la flèche et « il y a N min » en dessous.
    private func glucoseLeft(_ last: GlucoseReading?, subdued: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(last.map { $0.value(in: unit).fr(unit.fractionDigits) } ?? Self.dash)
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize()
                Text(unit.label).font(.subheadline).foregroundStyle(subdued).lineLimit(1).fixedSize()
            }
            Text(last.map { trendText(sensor) + " · " + age($0.date) } ?? Self.dash)
                .font(.footnote).foregroundStyle(subdued)
        }
    }

    /// À droite, en miroir : le pourcentage de temps dans la cible d'aujourd'hui (même taille que la glycémie) et
    /// « Dans la cible » en dessous. Toujours celui d'aujourd'hui, même quand on regarde une période passée.
    private func dayRangeRight(subdued: Color) -> some View {
        let percent = DashboardSummary.dayTimeInRange(now: live.now, calendar: .current, glucose: store.glucoseReadings, excluding: store.settings.suspectIntervals)
        return VStack(alignment: .trailing, spacing: 0) {
            Text(percent.map { "\($0.fr(0))%" } ?? Self.dash)
                .font(.system(size: 52, weight: .bold, design: .rounded))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text("Dans la cible").font(.subheadline).foregroundStyle(subdued)
        }
    }

    /// Classement de la glycémie par rapport à la cible (mêmes bornes que la pastille du Repas) ; nil sans mesure.
    enum GlucoseBand { case low, inRange, high }

    static func glucoseBand(value: Double?, low: Double, high: Double) -> GlucoseBand? {
        guard let value else { return nil }
        return value < low ? .low : value <= high ? .inRange : .high
    }

    /// Couleurs pleines, sombres en clair comme en sombre, pour garder le blanc lisible.
    private static func bandColor(_ band: GlucoseBand) -> Color {
        switch band {
        case .low: return Color(UIColor(hex: 0x1D5FB8))
        case .inRange: return Color(UIColor(hex: 0x17663A))
        case .high: return Color(UIColor(hex: 0xA3242B))
        }
    }

    /// Flèche d'après la pente du capteur (mg/dL par minute) ; « — » si la pente est inconnue.
    private func trendText(_ readings: [GlucoseReading]) -> String {
        guard let slope = GlucoseModel.trend(readings, unit: .mgdl) else { return Self.dash }
        switch slope {
        case ..<(-2): return "↓"
        case ..<(-1): return "↘"
        case ..<1: return "→"
        case ..<2: return "↗"
        default: return "↑"
        }
    }

    private func age(_ date: Date) -> String {
        "il y a \(max(0, Int(live.now.timeIntervalSince(date) / 60))) min"
    }

    // MARK: Tuiles

    private func pair(_ left: some View, _ right: some View) -> some View {
        HStack(spacing: 8) { left; right }
            .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
    }

    private var insulinTile: some View {
        StatTile(title: "Insuline active", value: live.insulinOnBoard.map { "\(ActiveInsulinDisplay.shown($0).fr(2)) U" } ?? Self.dash,
                 foreground: Theme.neutral, background: Theme.neutralSoft, titleFont: Self.tileTitleFont)
    }

    private var carbsTile: some View {
        let grams = Self.activeCarbs(meals: store.insulinMeals, at: live.now)
        return StatTile(title: "Glucides actifs", value: grams.map { "\($0.fr(0)) g" } ?? Self.dash,
                        foreground: Theme.carbs, background: Theme.carbsSoft, titleFont: Self.tileTitleFont)
    }

    /// Glucides actifs : nil (« — ») sans aucun repas connu, 0 seulement quand des repas existent et sont absorbés.
    static func activeCarbs(meals: [Meal], at date: Date) -> Double? {
        guard !meals.isEmpty else { return nil }
        return GlucoseModel.carbsOnBoard(meals: meals, at: date)
    }

    private var injectionTile: some View {
        let detail = lastBolus.map { bolus in
            "\(bolus.start.formatted(date: .omitted, time: .shortened)) · \(glucoseAt(bolus.start))"
        } ?? Self.dash
        return StatTile(title: "Bolus : dernière injection", value: lastBolus.map { "\($0.units.fr(2)) U" } ?? Self.dash,
                        detail: detail, foreground: Theme.neutral, background: Theme.neutralSoft,
                        titleFont: Self.tileTitleFont)
    }

    /// Glycémie de la mesure la plus proche de l'injection, « — » sans mesure à moins de 15 min.
    private func glucoseAt(_ date: Date) -> String {
        guard let near = sensor.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }),
              abs(near.date.timeIntervalSince(date)) <= Self.injectionReadingWindow else { return Self.dash }
        return "\(near.value(in: unit).fr(unit.fractionDigits)) \(unit.label)"
    }

    private var injectionModeTile: some View {
        modeTile(["Automatique", "Manuelle"], selected: lastBolus.map { $0.automatic ? 0 : 1 })
    }

    private var basalTile: some View {
        let device = live.device
        return StatTile(title: "Basale active", value: device?.activeBasalRate.map { "\($0.fr(2)) U/h" } ?? Self.dash,
                        detail: "Programmée : " + (device?.scheduledBasalRate.map { "\($0.fr(2)) U/h" } ?? Self.dash),
                        foreground: Theme.neutral, background: Theme.neutralSoft, titleFont: Self.tileTitleFont,
                        trailing: device?.activeBasalSince.map { $0.formatted(date: .omitted, time: .shortened) })
    }

    private var basalModeTile: some View {
        modeTile(["Programmée", "Modifiée par Loop"], selected: live.device?.basalModifiedByLoop.map { $0 ? 1 : 0 })
    }

    /// Deux lignes de texte, la bonne surlignée ; aucune surlignée si l'état est inconnu.
    private func modeTile(_ labels: [String], selected: Int?) -> some View {
        VStack(spacing: 6) {
            ForEach(labels.indices, id: \.self) { index in
                Text(labels[index])
                    .font(.subheadline.weight(selected == index ? .bold : .regular))
                    .foregroundStyle(selected == index ? Theme.accent : Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(selected == index ? Theme.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Boucle et appareils

    private var loopLine: some View {
        let device = live.device
        let loopText = device?.lastLoopCompleted.map { age($0) } ?? Self.dash
        let reservoir = device?.reservoirUnits.map { "\($0.fr(0)) U" } ?? Self.dash
        let patch = device?.patchDisplay?.text(at: live.now) ?? "indisponible"
        return Text("Boucle : \(loopText) · Réservoir : \(reservoir) · Patch : \(patch) · Capteur : \(wear(device?.sensorLifecyclePercent))")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private func wear(_ percent: Double?) -> String {
        percent.map { "usé à \(($0 * 100).fr(0)) %" } ?? Self.dash
    }

    // MARK: À vérifier

    private var checkSection: some View {
        Section {
            ForEach(issues, id: \.self) { issue in
                Label(issue.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Theme.warning)
            }
        } header: {
            Text("À vérifier")
        }
    }
}
