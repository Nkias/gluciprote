// Suivi : courbe de glycémie (sorti de TrendsView.swift).
import Charts
import SwiftUI

// MARK: - Glycémie

struct GlucoseTrend: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    /// Bolus et basale de la période, lus dans Loop.
    @State private var deliveries: [InsulinDelivery] = []
    @State private var period = Period.day
    /// Dernier jour de la période affichée (n'importe quelle heure de ce jour).
    @State private var anchor = Date.now

    /// Périodes glissantes : elles se terminent le jour choisi, pas à la fin de la semaine ou du mois du calendrier.
    enum Period: String, CaseIterable, Identifiable {
        case day, week, fortnight, month, quarter

        var id: String { rawValue }

        var label: String {
            switch self {
            case .day: "1 jour"
            case .week: "7 jours"
            case .fortnight: "14 jours"
            case .month: "30 jours"
            case .quarter: "3 mois"
            }
        }

        /// Nombre de jours affichés, dernier jour compris (« 3 mois » : 90 jours).
        var days: Int {
            switch self {
            case .day: 1
            case .week: 7
            case .fortnight: 14
            case .month: 30
            case .quarter: 90
            }
        }

        /// 14 jours et plus : une valeur par jour, pas la courbe minute par minute.
        var isDaily: Bool { days > 7 }

        /// Du début du premier jour à la fin du dernier jour.
        func interval(endingOn end: Date, calendar: Calendar = .current) -> DateInterval {
            let lastDay = calendar.startOfDay(for: end)
            let start = calendar.date(byAdding: .day, value: -(days - 1), to: lastDay) ?? lastDay
            let stop = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
            return DateInterval(start: start, end: stop)
        }
    }

    /// Moyenne, minimum et maximum d'une journée (vue Mois).
    struct DailyRange: Identifiable {
        let day: Date
        let average: Double
        let min: Double
        let max: Double
        var id: Date { day }
    }

    private var calendar: Calendar { .current }

    private var interval: DateInterval {
        period.interval(endingOn: anchor, calendar: calendar)
    }

    private var title: String {
        if period == .day {
            return anchor.formatted(.dateTime.weekday(.wide).day().month(.wide).year()).capitalized
        }
        let last = interval.end.addingTimeInterval(-1)
        return "\(interval.start.formatted(.dateTime.day().month(.abbreviated))) – \(last.formatted(.dateTime.day().month(.abbreviated).year()))"
    }

    /// Repas avec glucides de la période.
    private var carbMeals: [Meal] {
        store.meals.filter { $0.carbs > 0 && interval.contains($0.date) }
    }

    private var readings: [GlucoseReading] {
        store.settings.trustedReadings(store.glucoseReadings).filter { interval.contains($0.date) }
    }

    var body: some View {
        let unit = store.settings.glucoseUnit
        let readings = readings
        // Chiffres et graphe de la carte : affichés ici, et repris tels quels par l'export.
        let card = VStack(alignment: .leading, spacing: 12) {
                summary(readings, unit: unit)

                TrendOverlayChart(data: overlayData(readings, unit: unit), settings: store.settings)

                totals

                if let notice = store.settings.suspectNotice(in: interval) {
                    Text(notice).font(.footnote).foregroundStyle(.orange)
                }
            }
        Section {
            PeriodNavigator(
                period: $period,
                label: \.label,
                title: title,
                canGoForward: !interval.contains(.now),
                // Une période entière en arrière ou en avant (7 jours : le même jour de la semaine), jamais après aujourd'hui.
                move: { anchor = min(calendar.date(byAdding: .day, value: $0 * period.days, to: anchor) ?? anchor, .now) }
            )
            DatePicker(period == .day ? "Jour" : "Jusqu'au", selection: $anchor, in: ...Date.now, displayedComponents: .date)

            card
            .padding(.vertical, 4)
            .task(id: DeliveryQuery(
                interval: interval,
                readingCount: store.glucoseReadings.count,
                meals: store.meals.map(\.bolus),
                basalProfile: store.settings.basalProfile,
                basalStart: store.settings.basalProfileStart,
                basalOverrides: store.basalOverrides,
                basalPrograms: store.settings.basalPrograms
            )) {
                deliveries = await InsulinSource.deliveries(store: store, loop: loop, interval: interval)
            }
        } header: {
            TrendExportHeader(rubric: .glucose) {
                TrendExportContent(periodLabel: title, days: period.days, chart: AnyView(card), table: exportTable(readings, unit: unit))
            } title: {
                Text("Glycémie, glucides et insuline")
            }
        } footer: {
            Text(period.isDaily
                 ? "Une valeur par jour. Les courbes n'ont pas la même unité : lis la glycémie sur l'échelle de gauche, l'insuline (bolus et basale du jour) sur celle de droite. Insuline : \(insulinLegend). Les flèches reculent d'une période entière ; « Jusqu'au » choisit le dernier jour."
                 : "Les courbes n'ont pas la même unité : lis la glycémie sur l'échelle de gauche et l'insuline active sur celle de droite ; les glucides ont leur propre hauteur, la basale sa bande sous le zéro. Touche le graphique pour lire les valeurs. Insuline : \(insulinLegend). Les flèches reculent d'une période entière ; la date choisit le dernier jour.")
        }
    }

    /// Tout ce que le graphique superposé dessine, pour la période affichée.
    private func overlayData(_ readings: [GlucoseReading], unit: GlucoseUnit) -> TrendOverlayData {
        var data = TrendOverlayData(interval: interval, days: period.days, daily: period.isDaily)
        let points = readings.sorted { $0.date < $1.date }
            .map { TrendOverlayData.GlucosePoint(date: $0.date, value: $0.value(in: unit), isSensor: $0.source.isSensor) }
        let meals = carbMeals
        if period.isDaily {
            data.dailyGlucose = TrendOverlayData.dailyRanges(points, calendar: calendar)
            data.insulin = TrendOverlayData.dailyTotals(boluses.map { (date: $0.start, value: $0.units) }, calendar: calendar)
            data.basal = TrendOverlayData.dailyTotals(basals.map { (date: $0.start, value: $0.units) }, calendar: calendar)
            data.carbs = TrendOverlayData.dailyTotals(meals.map { (date: $0.date, value: $0.carbs) }, calendar: calendar)
        } else {
            data.glucose = points
            // Bolus de la période, plus ceux d'avant qui agissent encore à son début.
            let before = interval.start.addingTimeInterval(-store.settings.longestInsulinActiveDuration)
            let earlier = store.meals.filter { $0.bolus > 0 && $0.date >= before && $0.date < interval.start }
                .map { (date: $0.date, units: $0.bolus) }
            let doses = earlier + boluses.map { (date: $0.start, units: $0.units) }
            data.insulin = TrendOverlayData.activeInsulin(doses: doses, interval: DateInterval(start: interval.start, end: min(interval.end, .now)),
                                                          step: period == .day ? 300 : 1800, settings: store.settings)
            data.boluses = boluses.map { TrendOverlayData.Sample(date: $0.start, value: $0.units) }
            data.basal = TrendOverlayData.basalSteps(basals.map { (start: $0.start, end: $0.end, unitsPerHour: $0.unitsPerHour) },
                                                     interval: interval)
            data.basalBlocks = TrendOverlayData.basalBlocks(
                basals.map { (start: $0.start, end: $0.end, unitsPerHour: $0.unitsPerHour, netUnits: $0.netUnits) },
                interval: interval)
            data.carbs = meals.map { TrendOverlayData.Sample(date: $0.date, value: $0.carbs) }
        }
        return data
    }

    /// Données de la période pour l'export : une ligne par mesure, repas, bolus ou segment de basale.
    private func exportTable(_ readings: [GlucoseReading], unit: GlucoseUnit) -> TrendTable {
        var rows: [(date: Date, cells: [String])] = []
        rows += readings.map { ($0.date, [TrendCSV.stamp($0.date), "Glycémie", $0.value(in: unit).fr(unit.fractionDigits), unit.label]) }
        rows += carbMeals.map { ($0.date, [TrendCSV.stamp($0.date), "Glucides", $0.carbs.fr(0), "g"]) }
        rows += boluses.map { ($0.start, [TrendCSV.stamp($0.start), "Bolus", $0.units.fr(2), "U"]) }
        rows += basals.map { ($0.start, [TrendCSV.stamp($0.start), "Basale", $0.unitsPerHour.fr(2), "U/h"]) }
        return TrendTable(headers: ["Date et heure", "Type", "Valeur", "Unité"], rows: rows.sorted { $0.date < $1.date }.map(\.cells))
    }

    /// Totaux de la période, sous le graphique.
    @ViewBuilder
    private var totals: some View {
        let carbs = carbMeals.reduce(0) { $0 + $1.carbs }
        let bolusTotal = boluses.reduce(0) { $0 + $1.units }
        let basalTotal = basals.reduce(0) { $0 + $1.units }
        VStack(alignment: .leading, spacing: 2) {
            if carbs > 0 {
                Text(period == .day ? "Glucides : \(carbs.fr(0)) g"
                     : "Glucides : \(carbs.fr(0)) g au total, soit \((carbs / Double(period.days)).fr(0)) g par jour")
            }
            if !deliveries.isEmpty {
                Text("Insuline : \((bolusTotal + basalTotal).fr(1)) U au total, dont \(bolusTotal.fr(1)) U de bolus et \(basalTotal.fr(1)) U de basale")
            }
        }
        .font(.footnote)
    }

    private var insulinLegend: String {
        guard let loop else {
            return store.settings.basalProfile.isEmpty
                ? "bolus enregistrés avec les repas (U) ; saisis ton profil de basale dans la Configuration pour voir aussi la basale"
                : "basale de ton profil, avec tes basales temporaires et suspensions (U/h), et bolus enregistrés (U)"
        }
        return loop.isPumpConfigured
            ? "basale délivrée (U/h) et bolus (U), lus dans Loop"
            : "basale programmée dans Loop (U/h, Réglages thérapeutiques) et bolus enregistrés (U)"
    }

    /// Relance la lecture de l'insuline quand la période change ou que de nouvelles glycémies arrivent.
    private struct DeliveryQuery: Hashable {
        let interval: DateInterval
        let readingCount: Int
        let meals: [Double]
        let basalProfile: [BasalSegment]
        let basalStart: Date
        let basalOverrides: [BasalOverride]
        let basalPrograms: [BasalProgram]
    }

    private var boluses: [InsulinDelivery] {
        deliveries.filter { $0.kind == .bolus && $0.units > 0 }
    }

    private var basals: [InsulinDelivery] {
        deliveries.filter { $0.kind == .basal }
    }

    @ViewBuilder
    private func summary(_ readings: [GlucoseReading], unit: GlucoseUnit) -> some View {
        if !readings.isEmpty {
            let settings = store.settings
            let values = readings.map { $0.value(in: unit) }
            let average = values.reduce(0, +) / Double(values.count)
            let hypos = values.filter { $0 < unit.hypoThreshold }.count
            let inRange = values.filter { $0 >= settings.rangeLow && $0 <= settings.rangeHigh }.count
            HStack(spacing: 8) {
                StatTile(
                    title: "Dans la plage",
                    value: "\((Double(inRange) / Double(values.count) * 100).fr(0)) %",
                    detail: "\(settings.rangeLow.fr(unit.fractionDigits))–\(settings.rangeHigh.fr(unit.fractionDigits))",
                    foreground: Theme.good,
                    background: Theme.goodSoft
                )
                StatTile(
                    title: "Moyenne",
                    value: average.fr(unit.fractionDigits),
                    detail: "\(values.count) mesure\(values.count > 1 ? "s" : "")",
                    foreground: Theme.neutral,
                    background: Theme.neutralSoft
                )
                StatTile(
                    title: "Hypos",
                    value: "\(hypos)",
                    detail: "sous \(unit.hypoThreshold.fr(unit.fractionDigits))",
                    foreground: hypos > 0 ? Theme.danger : Theme.neutral,
                    background: hypos > 0 ? Theme.dangerSoft : Theme.neutralSoft
                )
            }
        }
    }
}
