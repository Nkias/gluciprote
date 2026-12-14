import Charts
import SwiftUI

/// Données du graphique superposé de Suivi : glycémie, insuline des bolus, basale et glucides dans un seul cadre,
/// sur le même axe du temps (demande du 18/11/2026). Fonctions pures, testées.
struct TrendOverlayData {
    struct Sample: Identifiable, Equatable {
        let date: Date
        let value: Double
        var id: Date { date }
    }

    struct GlucosePoint: Identifiable, Equatable {
        let date: Date
        let value: Double
        let isSensor: Bool
        var id: Date { date }
    }

    /// Glycémie d'une journée : moyenne, plus basse, plus haute.
    struct DayRange: Identifiable, Equatable {
        let day: Date
        let average: Double
        let min: Double
        let max: Double
        var id: Date { day }
    }

    var interval: DateInterval
    /// Nombre de jours affichés (1, 7, 14, 30, 90) : règle les graduations du temps.
    var days: Int
    /// Vrai : une valeur par jour (14 jours et plus). Faux : courbes heure par heure (1 jour, 7 jours).
    var daily: Bool

    /// Heure par heure : mesures du capteur et saisies.
    var glucose: [GlucosePoint] = []
    /// Par jour : moyenne, minimum, maximum.
    var dailyGlucose: [DayRange] = []
    /// Heure par heure : insuline active des bolus (U). Par jour : total des bolus du jour (U).
    var insulin: [Sample] = []
    /// Heure par heure seulement : chaque bolus (U), repéré sur la courbe d'insuline active.
    var boluses: [Sample] = []
    /// Heure par heure : débit de basale (U/h), en escalier. Par jour : total de basale du jour (U).
    var basal: [Sample] = []
    /// Glucides de chaque repas, ou du jour (g).
    var carbs: [Sample] = []
    /// Heure par heure : basale délivrée et basale prévue, bloc par bloc, pour la bande sous le zéro.
    var basalBlocks: [BasalBlock] = []

    /// Ce que la boucle a fait de la basale sur un bloc.
    enum BasalChange: Equatable {
        case increased, reduced, unchanged, unknown
    }

    /// Bloc de basale à débit constant : débit délivré, et débit prévu par le programme (nil : inconnu, sans
    /// l'écart au programme que donne Loop).
    struct BasalBlock: Identifiable, Equatable {
        let start: Date
        let end: Date
        let rate: Double
        let scheduled: Double?
        var id: Date { start }

        var change: BasalChange {
            guard let scheduled else { return .unknown }
            if rate > scheduled + 0.01 { return .increased }
            if rate < scheduled - 0.01 { return .reduced }
            return .unchanged
        }
    }

    /// Blocs de basale rognés à la période. Le débit prévu se retrouve depuis l'écart au programme de Loop
    /// (`InsulinDelivery.netUnits`) : prévu = délivré - écart / durée, sur le segment entier.
    static func basalBlocks(_ segments: [(start: Date, end: Date, unitsPerHour: Double, netUnits: Double?)],
                            interval: DateInterval) -> [BasalBlock] {
        segments.compactMap { segment in
            let hours = segment.end.timeIntervalSince(segment.start) / 3600
            let start = max(segment.start, interval.start), end = min(segment.end, interval.end)
            guard end > start, hours > 0 else { return nil }
            let scheduled = segment.netUnits.map { max(segment.unitsPerHour - $0 / hours, 0) }
            return BasalBlock(start: start, end: end, rate: segment.unitsPerHour, scheduled: scheduled)
        }
        .sorted { $0.start < $1.start }
    }

    /// Ce que montre la bulle quand on touche le graphique.
    struct Reading: Equatable {
        var glucose: Double?
        var basal: BasalBlock?
        var activeInsulin: Double?
        var carbs: Double?
        var bolus: Double?
    }

    /// Valeurs à l'heure touchée : glycémie la plus proche (15 min au plus), bloc de basale en cours, insuline
    /// active la plus proche (1 h au plus), repas et bolus à 20 min au plus.
    func reading(at date: Date) -> Reading {
        func nearest<T>(_ items: [T], _ when: (T) -> Date, within limit: TimeInterval) -> T? {
            items.filter { abs(when($0).timeIntervalSince(date)) <= limit }
                .min { abs(when($0).timeIntervalSince(date)) < abs(when($1).timeIntervalSince(date)) }
        }
        return Reading(
            glucose: nearest(glucose, \.date, within: 900)?.value,
            basal: basalBlocks.first { $0.start <= date && date < $0.end },
            activeInsulin: nearest(insulin, \.date, within: 3600)?.value,
            carbs: nearest(carbs, \.date, within: 1200)?.value,
            bolus: nearest(boluses, \.date, within: 1200)?.value)
    }

    /// Insuline active des bolus, échantillonnée sur la période. Chaque dose agit selon la courbe en vigueur à sa
    /// date (`Settings.insulinCurve`). Les doses d'avant la période comptent tant qu'elles agissent encore.
    static func activeInsulin(doses: [(date: Date, units: Double)], interval: DateInterval, step: TimeInterval,
                              settings: Settings) -> [Sample] {
        guard step > 0, doses.contains(where: { $0.units > 0 }) else { return [] }
        var samples: [Sample] = []
        var date = interval.start
        while date <= interval.end {
            let active = doses.filter { $0.date <= date && $0.units > 0 }.reduce(0.0) { total, dose in
                total + dose.units * GlucoseModel.insulinRemaining(date.timeIntervalSince(dose.date) / 60,
                                                                   curve: settings.insulinCurve(at: dose.date))
            }
            samples.append(Sample(date: date, value: active))
            date = date.addingTimeInterval(step)
        }
        return samples
    }

    /// Débit de basale en escalier : un point à chaque changement de débit, et un dernier point à la fin, pour que
    /// le trait aille jusqu'au bout. Les segments sont rognés à la période.
    static func basalSteps(_ segments: [(start: Date, end: Date, unitsPerHour: Double)], interval: DateInterval) -> [Sample] {
        let clipped = segments
            .map { (start: max($0.start, interval.start), end: min($0.end, interval.end), rate: $0.unitsPerHour) }
            .filter { $0.end > $0.start }
            .sorted { $0.start < $1.start }
        var samples: [Sample] = []
        for segment in clipped where samples.last?.value != segment.rate || samples.isEmpty {
            samples.append(Sample(date: segment.start, value: segment.rate))
        }
        if let last = clipped.last, let rate = samples.last?.value, last.end > (samples.last?.date ?? last.end) {
            samples.append(Sample(date: last.end, value: rate))
        }
        return samples
    }

    /// Total par jour (à midi du jour, pour être centré sur sa colonne).
    static func dailyTotals(_ items: [(date: Date, value: Double)], calendar: Calendar = .current) -> [Sample] {
        Dictionary(grouping: items) { calendar.startOfDay(for: $0.date) }
            .map { day, items in Sample(date: day.addingTimeInterval(12 * 3600), value: items.reduce(0) { $0 + $1.value }) }
            .filter { $0.value > 0 }
            .sorted { $0.date < $1.date }
    }

    static func dailyRanges(_ points: [GlucosePoint], calendar: Calendar = .current) -> [DayRange] {
        Dictionary(grouping: points) { calendar.startOfDay(for: $0.date) }
            .map { day, points in
                let values = points.map(\.value)
                return DayRange(day: day.addingTimeInterval(12 * 3600), average: values.reduce(0, +) / Double(values.count),
                                min: values.min() ?? 0, max: values.max() ?? 0)
            }
            .sorted { $0.day < $1.day }
    }

    /// Valeur « ronde » juste au-dessus du maximum, pour graduer l'échelle de droite (2, 5, 10, 20, 50…).
    static func niceCeiling(_ value: Double) -> Double {
        guard value > 0 else { return 1 }
        let power = pow(10, floor(log10(value)))
        for step in [1.0, 2, 5, 10] where value <= step * power { return step * power }
        return 10 * power
    }

    /// Hauteur, sur l'échelle de la glycémie, du débit de basale dans sa bande sous le zéro (demande du
    /// 05/12/2026 : une courbe des variations, sans valeurs écrites). Débit nul en bas de la bande, débit le plus
    /// haut à 90 % de sa hauteur, pour garder un liseré sous le zéro.
    static func basalBandLevel(rate: Double, basalTop: Double, band: Double) -> Double {
        guard basalTop > 0 else { return -band }
        return -band + min(max(rate, 0) / basalTop, 1) * band * 0.9
    }

    /// Graduations de la glycémie, de zéro au haut de l'échelle (environ cinq), jamais dans la bande de la basale.
    static func glucoseTicks(top: Double) -> [Double] {
        let step = niceCeiling(top / 5)
        return Array(stride(from: 0, through: top, by: step))
    }
}

/// Graphique superposé : une courbe pour la glycémie, une pour l'insuline des bolus, une pour la basale, et des
/// bâtons pour les glucides, dans un seul cadre gradué dans le temps, avec sa légende.
/// Les unités diffèrent : l'échelle de gauche est celle de la glycémie, celle de droite celle de l'insuline ; les
/// glucides ont leur propre hauteur. Heure par heure, la basale a sa bande sous le zéro : ce que la boucle a
/// ajouté (orange) ou retiré (bleu clair) par rapport au programme (trait gris), sans valeur écrite ; les valeurs
/// s'affichent en touchant le graphique (demande du 05/12/2026, v98).
struct TrendOverlayChart: View {
    let data: TrendOverlayData
    let settings: Settings
    @State private var selected: Date?

    /// `selected` : heure déjà touchée à l'ouverture (aperçus) ; nil d'habitude.
    init(data: TrendOverlayData, settings: Settings, selected: Date? = nil) {
        self.data = data
        self.settings = settings
        _selected = State(initialValue: selected)
    }

    static let glucoseColor = Theme.accent
    static let insulinColor = Color.blue
    static let basalColor = Color.purple
    static let basalUpColor = Color.orange
    static let basalDownColor = Color.cyan
    static let scheduledColor = Color.gray
    static let carbsColor = Theme.carbs

    private var unit: GlucoseUnit { settings.glucoseUnit }
    private var showsValues: Bool { data.days == 1 }

    /// Haut de l'échelle de glycémie.
    private var top: Double {
        let highest = (data.daily ? data.dailyGlucose.map(\.max) : data.glucose.map(\.value)).max() ?? 0
        return max(highest, settings.rangeHigh) * 1.15
    }

    /// Haut de l'échelle de droite (insuline, en U). Par jour, la basale la partage : même unité.
    private var insulinTop: Double {
        let values = data.insulin.map(\.value) + (data.daily ? data.basal.map(\.value) : [])
        return TrendOverlayData.niceCeiling(values.max() ?? 0)
    }

    /// Les courbes d'insuline occupent au plus la moitié basse du cadre, pour laisser la glycémie lisible.
    private var insulinScale: Double { top * 0.5 / insulinTop }
    private var basalScale: Double {
        data.daily ? insulinScale : top * 0.22 / max(data.basal.map(\.value).max() ?? 0, 0.05)
    }
    private var carbsScale: Double { top * 0.3 / max(data.carbs.map(\.value).max() ?? 0, 1) }

    /// Bande de la basale sous le zéro, heure par heure seulement.
    private var hasBasalBand: Bool { !data.daily && !data.basalBlocks.isEmpty }
    private var basalBand: Double { hasBasalBand ? top * 0.22 : 0 }
    /// Débit le plus haut que la bande peut montrer (délivré ou prévu), arrondi.
    private var basalTop: Double {
        TrendOverlayData.niceCeiling(data.basalBlocks.flatMap { [$0.rate, $0.scheduled ?? 0] }.max() ?? 0)
    }
    private func bandLevel(_ rate: Double) -> Double {
        TrendOverlayData.basalBandLevel(rate: rate, basalTop: basalTop, band: basalBand)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Glycémie (\(unit.label))").font(.caption2).foregroundStyle(Self.glucoseColor)
                Spacer()
                Text(data.daily ? "Insuline (U par jour)" : "Insuline active (U)").font(.caption2).foregroundStyle(Self.insulinColor)
            }
            chart
            legend
        }
    }

    private var chart: some View {
        Chart {
            targetMarks
            carbMarks
            basalMarks
            basalBandMarks
            insulinMarks
            glucoseMarks
            selectionMarks
        }
        .chartXScale(domain: data.interval.start...data.interval.end)
        .chartYScale(domain: -basalBand...top)
        .chartXAxis { xAxis }
        .chartXSelection(value: $selected)
        .chartYAxis {
            AxisMarks(position: .leading, values: TrendOverlayData.glucoseTicks(top: top)) { _ in
                AxisGridLine()
                AxisValueLabel().foregroundStyle(Self.glucoseColor)
            }
            // Échelle de droite : les unités d'insuline, replacées à la hauteur où la courbe les dessine.
            AxisMarks(position: .trailing, values: rightTicks) { value in
                AxisValueLabel { rightLabel(value.as(Double.self) ?? 0) }
            }
        }
        .frame(height: hasBasalBand ? 360 : 300)
        .overlay {
            if data.glucose.isEmpty, data.dailyGlucose.isEmpty {
                Text("Aucune glycémie sur cette période").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ChartContentBuilder
    private var targetMarks: some ChartContent {
        RectangleMark(xStart: .value("Début", data.interval.start), xEnd: .value("Fin", data.interval.end),
                      yStart: .value("Bas", settings.rangeLow), yEnd: .value("Haut", settings.rangeHigh))
            .foregroundStyle(Theme.good.opacity(0.12))
        RuleMark(y: .value("Hypoglycémie", unit.hypoThreshold))
            .lineStyle(StrokeStyle(lineWidth: 1))
            .foregroundStyle(Theme.danger.opacity(0.6))
    }

    /// Glucides : bâtons, derrière les courbes.
    @ChartContentBuilder
    private var carbMarks: some ChartContent {
        let width: CGFloat = data.daily ? 5 : (showsValues ? 8 : 4)
        let scale = carbsScale
        ForEach(data.carbs) { item in
            BarMark(x: .value("Date", item.date), yStart: .value("Zéro", 0.0), yEnd: .value("Glucides", item.value * scale),
                    width: .fixed(width))
                .foregroundStyle(Self.carbsColor.opacity(0.75))
        }
    }

    /// Basale par jour : trait en pointillés du total du jour. Heure par heure, la basale est dans sa bande.
    @ChartContentBuilder
    private var basalMarks: some ChartContent {
        let scale = basalScale
        let method: InterpolationMethod = .linear
        ForEach(data.daily ? data.basal : []) { item in
            LineMark(x: .value("Date", item.date), y: .value("Basale", item.value * scale), series: .value("Série", "basale"))
                .interpolationMethod(method)
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .foregroundStyle(Self.basalColor)
        }
    }

    /// Insuline des bolus : insuline active (heure par heure) ou total du jour, et un triangle par bolus.
    @ChartContentBuilder
    private var insulinMarks: some ChartContent {
        let scale = insulinScale
        ForEach(data.insulin) { item in
            LineMark(x: .value("Date", item.date), y: .value("Insuline", item.value * scale), series: .value("Série", "insuline"))
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2))
                .foregroundStyle(Self.insulinColor)
        }
        ForEach(data.boluses) { bolus in
            PointMark(x: .value("Bolus", bolus.date), y: .value("Bolus", bolus.value * scale))
                .symbol(.triangle)
                .symbolSize(showsValues ? 50 : 25)
                .foregroundStyle(Self.insulinColor)
        }
    }

    /// Bande de la basale sous le zéro : fond clair, trait gris du programme, et entre le programme et le débit
    /// délivré, orange quand la boucle a ajouté, bleu clair quand elle a réduit ou coupé. Débit prévu inconnu :
    /// le débit délivré seul, en violet.
    @ChartContentBuilder
    private var basalBandMarks: some ChartContent {
        if hasBasalBand {
            RectangleMark(xStart: .value("Début", data.interval.start), xEnd: .value("Fin", data.interval.end),
                          yStart: .value("Bas", -basalBand), yEnd: .value("Haut", -basalBand * 0.03))
                .foregroundStyle(Color.secondary.opacity(0.08))
        }
        ForEach(hasBasalBand ? data.basalBlocks : []) { block in
            let delivered = bandLevel(block.rate)
            if let scheduled = block.scheduled {
                let planned = bandLevel(scheduled)
                if block.change != .unchanged {
                    RectangleMark(xStart: .value("Début", block.start), xEnd: .value("Fin", block.end),
                                  yStart: .value("Prévu", planned), yEnd: .value("Délivré", delivered))
                        .foregroundStyle((block.change == .increased ? Self.basalUpColor : Self.basalDownColor).opacity(0.75))
                }
                RectangleMark(xStart: .value("Début", block.start), xEnd: .value("Fin", block.end),
                              yStart: .value("Prévu", planned - basalBand * 0.012), yEnd: .value("Prévu", planned + basalBand * 0.012))
                    .foregroundStyle(Self.scheduledColor)
            } else {
                RectangleMark(xStart: .value("Début", block.start), xEnd: .value("Fin", block.end),
                              yStart: .value("Bas", -basalBand), yEnd: .value("Délivré", delivered))
                    .foregroundStyle(Self.basalColor.opacity(0.5))
            }
        }
    }

    /// Doigt posé sur le graphique : trait vertical et bulle des valeurs de cette heure.
    @ChartContentBuilder
    private var selectionMarks: some ChartContent {
        if let selected, !data.daily {
            RuleMark(x: .value("Heure", selected))
                .lineStyle(StrokeStyle(lineWidth: 1))
                .foregroundStyle(Color.primary.opacity(0.4))
                .annotation(position: .top, spacing: 0,
                            overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                    bubble(selected)
                }
        }
    }

    private func bubble(_ date: Date) -> some View {
        let reading = data.reading(at: date)
        return VStack(alignment: .leading, spacing: 2) {
            Text(date, format: .dateTime.weekday(.abbreviated).hour().minute()).bold()
            if let glucose = reading.glucose {
                Text("Glycémie \(glucose.fr(unit.fractionDigits)) \(unit.label)").foregroundStyle(Self.glucoseColor)
            }
            if let basal = reading.basal {
                Text("Basale \(basal.rate.fr(2)) U/h" + (basal.scheduled.map { " (prévue \($0.fr(2)))" } ?? ""))
                    .foregroundStyle(Self.basalColor)
            }
            if let active = reading.activeInsulin {
                Text("Insuline active \(active.fr(1)) U").foregroundStyle(Self.insulinColor)
            }
            if let bolus = reading.bolus {
                Text("Bolus \(bolus.fr(settings.bolusDigits)) U").foregroundStyle(Self.insulinColor)
            }
            if let carbs = reading.carbs {
                Text("Repas \(carbs.fr(0)) g").foregroundStyle(Self.carbsColor)
            }
        }
        .font(.caption2)
        .padding(6)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
    }

    /// Glycémie, par-dessus tout.
    @ChartContentBuilder
    private var glucoseMarks: some ChartContent {
        let hypo = unit.hypoThreshold
        ForEach(data.dailyGlucose) { day in
            RuleMark(x: .value("Jour", day.day), yStart: .value("Min", day.min), yEnd: .value("Max", day.max))
                .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
                .foregroundStyle(Self.glucoseColor.opacity(0.25))
            LineMark(x: .value("Jour", day.day), y: .value("Glycémie", day.average), series: .value("Série", "glycémie"))
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                .foregroundStyle(Self.glucoseColor)
            PointMark(x: .value("Jour", day.day), y: .value("Glycémie", day.average))
                .symbolSize(20)
                .foregroundStyle(day.min < hypo ? Theme.danger : Self.glucoseColor)
        }
        ForEach(data.glucose.filter(\.isSensor)) { point in
            LineMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value), series: .value("Série", "glycémie"))
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                .foregroundStyle(Self.glucoseColor)
        }
        ForEach(data.glucose.filter { !$0.isSensor }) { point in
            PointMark(x: .value("Heure", point.date), y: .value("Glycémie", point.value))
                .symbolSize(showsValues ? 50 : 25)
                .foregroundStyle(point.value < hypo ? Theme.danger : Self.glucoseColor)
        }
    }

    /// Hauteurs, sur l'échelle de la glycémie, où s'écrivent 0, la moitié et le haut de l'échelle d'insuline.
    private var rightTicks: [Double] {
        [0, 0.5, 1].map { $0 * insulinTop * insulinScale } + (hasBasalBand ? [-basalBand / 2] : [])
    }

    @ViewBuilder
    private func rightLabel(_ position: Double) -> some View {
        if position < 0 {
            Text("Basale").foregroundStyle(Self.basalColor)
        } else {
            Text((position / insulinScale).fr(insulinTop < 5 ? 1 : 0)).foregroundStyle(Self.insulinColor)
        }
    }

    /// Heures sur un jour, jours ensuite : le temps est toujours gradué.
    @AxisContentBuilder
    private var xAxis: some AxisContent {
        switch data.days {
        case 1:
            AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.hour())
            }
        case 2...7:
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.weekday(.abbreviated).day())
            }
        case 8...14:
            AxisMarks(values: .stride(by: .day, count: 2)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.day().month(.defaultDigits))
            }
        case 15...31:
            AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        default:
            AxisMarks(values: .stride(by: .day, count: 21)) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 5) {
            legendRow(line(Self.glucoseColor, width: 2.5),
                      data.daily ? "Glycémie moyenne du jour (trait clair : de la plus basse à la plus haute) — échelle de gauche"
                                 : "Glycémie (capteur ; points : saisies au doigt) — échelle de gauche")
            legendRow(line(Self.insulinColor, width: 2),
                      data.daily ? "Bolus : total du jour — échelle de droite"
                                 : "Insuline active des bolus : monte à chaque bolus (triangle), puis s'épuise — échelle de droite")
            if data.daily {
                legendRow(line(Self.basalColor, width: 1.5, dash: [4, 3]), "Basale : total du jour — échelle de droite")
            } else {
                legendRow(line(Self.scheduledColor, width: 2), "Bande « Basale », sous le zéro : trait gris, la basale prévue par le programme")
                legendRow(RoundedRectangle(cornerRadius: 2).fill(Self.basalUpColor.opacity(0.75)).frame(width: 22, height: 10),
                          "Orange : la boucle a ajouté de la basale")
                legendRow(RoundedRectangle(cornerRadius: 2).fill(Self.basalDownColor.opacity(0.75)).frame(width: 22, height: 10),
                          "Bleu clair : la boucle a réduit ou coupé la basale")
                if data.basalBlocks.contains(where: { $0.scheduled == nil }) {
                    legendRow(RoundedRectangle(cornerRadius: 2).fill(Self.basalColor.opacity(0.5)).frame(width: 22, height: 10),
                              "Violet : basale délivrée, sans le programme pour comparer")
                }
            }
            legendRow(RoundedRectangle(cornerRadius: 1).fill(Self.carbsColor.opacity(0.75)).frame(width: 6, height: 14).frame(width: 22),
                      data.daily ? "Bâtons : glucides du jour" : "Bâtons : glucides de chaque repas")
            if !data.daily {
                legendRow(Image(systemName: "hand.point.up.left").frame(width: 22),
                          "Touche le graphique pour lire les valeurs de l'heure : glycémie, basale, insuline, repas")
            }
            legendRow(RoundedRectangle(cornerRadius: 2).fill(Theme.good.opacity(0.25)).frame(width: 22, height: 10),
                      "Bande verte : plage cible. Trait rouge : seuil d'hypoglycémie")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func legendRow(_ symbol: some View, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            symbol.alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func line(_ color: Color, width: Double, dash: [CGFloat] = []) -> some View {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 5))
            path.addLine(to: CGPoint(x: 22, y: 5))
        }
        .stroke(color, style: StrokeStyle(lineWidth: width, dash: dash))
        .frame(width: 22, height: 10)
    }
}
