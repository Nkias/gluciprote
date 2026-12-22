import Foundation

/// Rapport complet (v98, spec 2.3) : première page « en une minute » et tableaux ajoutés à partir des chiffres de Loop
/// (`CareReportLoopData`). Sans données de Loop, rien de tout cela n'apparaît et le rapport reste celui d'avant.
extension MedicalExport {
    // MARK: Synthèse de la première page

    /// Part du temps en boucle fermée (0 à 100) : durée des périodes de pilotage « Fermée … » sur la durée de la période.
    /// nil : aucune période de pilotage connue.
    static func closedLoopShare(_ periods: [PilotPeriod], in interval: DateInterval) -> Double? {
        guard !periods.isEmpty, interval.duration > 0 else { return nil }
        var closed = 0.0
        for period in periods where period.label.hasPrefix("Fermée") {
            let low = max(period.start, interval.start), high = min(period.end, interval.end)
            if high > low { closed += high.timeIntervalSince(low) }
        }
        return closed / interval.duration * 100
    }

    /// « 45 min », « 2 h », « 2 h 15 ».
    static func duration(minutes: Double) -> String {
        let total = Int(minutes.rounded())
        if total < 60 { return "\(total) min" }
        let h = total / 60, m = total % 60
        return m == 0 ? "\(h) h" : "\(h) h \(String(format: "%02d", m))"
    }

    /// Les jours les plus difficiles. Classement proposé, à valider : temps sous 54, puis sous 70, puis au-dessus
    /// de 250, puis le jour le plus récent. Seuls les jours avec au moins une mesure hors zone sont retenus.
    static func hardestDays(_ charts: Charts, count: Int = 3, calendar: Calendar = .current) -> [(day: Date, reason: String)] {
        let candidates = charts.glucoseDays.filter { $0.veryLow > 0 || $0.low > 0 || $0.veryHigh > 0 }
        let ranked = candidates.sorted {
            if $0.veryLow != $1.veryLow { return $0.veryLow > $1.veryLow }
            if $0.veryLow + $0.low != $1.veryLow + $1.low { return $0.veryLow + $0.low > $1.veryLow + $1.low }
            if $0.veryHigh != $1.veryHigh { return $0.veryHigh > $1.veryHigh }
            return $0.start > $1.start
        }
        return ranked.prefix(count).map { bucket in
            let hypos = charts.hypos.filter { calendar.isDate($0.start, inSameDayAs: bucket.start) }
            let night = hypos.filter { $0.context == "nuit" }.count
            var parts: [String] = []
            if !hypos.isEmpty {
                var text = hypos.count == 1 ? "1 hypo" : "\(hypos.count) hypos"
                if night > 0 { text += night == 1 ? " dont une la nuit" : " dont \(night) la nuit" }
                parts.append(text)
            }
            if bucket.veryHigh > 0 {
                parts.append("\(duration(minutes: bucket.veryHigh / 100 * 1440)) au-dessus de 250")
            }
            if parts.isEmpty { parts.append("\(duration(minutes: (bucket.veryLow + bucket.low) / 100 * 1440)) sous 70") }
            return (day: bucket.start, reason: parts.joined(separator: " ; "))
        }
    }

    /// Les sept blocs de la première page, dans l'ordre voulu. Vide sans données de Loop.
    /// `pageOf` : numéro de la page de courbes d'un jour, quand le rapport en a une.
    static func synthesis(_ charts: Charts, calendar: Calendar = .current,
                          pageOf: (Date) -> Int? = { _ in nil }) -> [String] {
        guard let loop = charts.loop, charts.tracksGlucose else { return [] }
        var lines: [String] = []

        // 1. Temps dans la cible et GMI, avec la période précédente.
        func indicator(_ prefix: String) -> Charts.Indicator? { charts.indicators.first { $0.label.hasPrefix(prefix) } }
        if let tir = indicator("Temps dans la cible"), let gmi = indicator("GMI") {
            lines.append("Temps dans la cible 70–180 : \(tir.current) % (période précédente : \(tir.previous) %). "
                + "GMI : \(gmi.current) % (période précédente : \(gmi.previous) %).")
        } else {
            lines.append("Temps dans la cible et GMI : pas assez de mesures du capteur.")
        }

        // 2. Hypos, dont la nuit.
        let night = charts.hypos.filter { $0.context == "nuit" }.count
        lines.append("Hypoglycémies (< 70) : \(charts.hypos.count), dont \(night) la nuit (0 h à 6 h).")

        // 3. Dose totale par jour, parts basale et bolus.
        let doseDays = loop.days.filter { $0.bolusTotal + $0.basalDelivered > 0 }
        if !doseDays.isEmpty {
            let n = Double(doseDays.count)
            let basal = doseDays.reduce(0) { $0 + $1.basalDelivered } / n
            let bolus = doseDays.reduce(0) { $0 + $1.bolusTotal } / n
            let total = basal + bolus
            lines.append("Dose totale par jour : \(fr(total, 1)) U en moyenne sur \(doseDays.count) jours, "
                + "basale \(fr(basal, 1)) U (\(fr(basal / total * 100, 0)) %) et bolus \(fr(bolus, 1)) U (\(fr(bolus / total * 100, 0)) %).")
        } else if !charts.insulin.isEmpty {
            let n = Double(charts.insulin.count)
            let basal = charts.insulin.reduce(0) { $0 + $1.basal } / n, bolus = charts.insulin.reduce(0) { $0 + $1.bolus } / n
            lines.append("Dose totale par jour : \(fr(basal + bolus, 1)) U, basale \(fr(basal, 1)) U et bolus \(fr(bolus, 1)) U.")
        } else {
            lines.append("Dose totale par jour : non disponible.")
        }

        // 4. Part du temps en boucle fermée.
        if let share = closedLoopShare(loop.pilotPeriods, in: charts.interval) {
            lines.append("Temps en boucle fermée : \(fr(share, 0)) % de la période.")
        } else {
            lines.append("Temps en boucle fermée : pilotage non connu sur la période.")
        }

        // 5. Changements de réglages : nombre, 3 plus récents.
        if loop.settingsChanges.isEmpty {
            lines.append("Changements de réglages : aucun.")
        } else {
            let recent = loop.settingsChanges.sorted { $0.date > $1.date }.prefix(3)
                .map { "\(shortDay($0.date, calendar)) : \($0.text)" }
            lines.append("Changements de réglages : \(loop.settingsChanges.count)\n" + recent.joined(separator: "\n"))
        }

        // 6. Écarts avec la pompe.
        if loop.limits.contains("Pompe non lue sur la période") {
            lines.append("Écarts avec la pompe : Pompe non lue sur la période.")
        } else {
            let found = loop.days.reduce(0) { $0 + $1.discrepancies }
            let corrected = loop.days.reduce(0) { $0 + $1.corrections }
            lines.append(found == 0 ? "Écarts avec la pompe : Aucun écart."
                : "Écarts avec la pompe : \(found), dont \(corrected) corrigé\(corrected > 1 ? "s" : "").")
        }

        // 7. Les jours les plus difficiles.
        let hard = hardestDays(charts, calendar: calendar)
        if hard.isEmpty {
            lines.append("Jours les plus difficiles : aucun jour avec hypo ou passage au-dessus de 250.")
        } else {
            lines.append("Jours les plus difficiles :\n" + hard.map { entry in
                let page = pageOf(entry.day).map { " (courbes page \($0))" } ?? ""
                return "\(shortDay(entry.day, calendar)) : \(entry.reason)\(page)"
            }.joined(separator: "\n"))
        }
        return lines
    }

    // MARK: Tableaux ajoutés

    /// Tableaux du rapport complet, seulement ceux qui ont des lignes.
    static func loopTables(_ inputs: ReportInputs, loop: CareReportLoopData,
                           interval: DateInterval, calendar: Calendar) -> [Table] {
        let name = inputs.firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        let who = name.isEmpty ? "Moi" : name
        let days = loop.days.filter { interval.end > $0.day && interval.start < $0.day.addingTimeInterval(86_400) }.sorted { $0.day < $1.day }
        var tables: [Table] = []

        tables.append(Table(
            title: "Insuline par jour et par origine",
            note: "Bolus en unités, même total que le bilan du jour de Loop ; basale réellement délivrée.",
            header: ["Jour"] + CareBolusOrigin.allCases.map { $0.label(firstName: who) } + ["Bolus", "Basale", "Total"],
            rows: days.filter { $0.bolusTotal + $0.basalDelivered > 0 }.map { day in
                [shortDay(day.day, calendar)] + CareBolusOrigin.allCases.map { fr(day.bolusByOrigin[$0] ?? 0, 1) }
                    + [fr(day.bolusTotal, 1), fr(day.basalDelivered, 1), fr(day.bolusTotal + day.basalDelivered, 1)]
            },
            widths: [1.6, 1.2, 1.4, 1.4, 1, 1.2, 1, 1, 1]))

        tables.append(Table(
            title: "Basale programmée et délivrée",
            header: ["Jour", "Programmée U", "Délivrée U", "Écart U"],
            rows: days.filter { $0.basalScheduled > 0 || $0.basalDelivered > 0 }.map {
                [shortDay($0.day, calendar), fr($0.basalScheduled, 2), fr($0.basalDelivered, 2), fr($0.basalDelivered - $0.basalScheduled, 2)]
            },
            widths: [1.6, 1, 1, 1]))

        tables.append(Table(
            title: "Réservoir par jour",
            note: "Seuls les jours avec un écart signalé entre Loop et le réservoir de la pompe figurent ici.",
            header: ["Jour", "Écart du réservoir"],
            rows: days.compactMap { day in day.reservoirLine.map { [shortDay(day.day, calendar), $0] } },
            widths: [1.6, 6]))

        let cutMinutes = days.reduce(0) { $0 + $1.cutMinutes }
        tables.append(Table(
            title: "Coupures et suspensions",
            note: loop.cuts.isEmpty ? "" : "\(loop.cuts.count) coupure\(loop.cuts.count > 1 ? "s" : ""), \(duration(minutes: cutMinutes)) au total.",
            header: ["Début", "Fin", "Raison"],
            rows: loop.cuts.sorted { $0.start < $1.start }.map { [stamp($0.start, calendar), $0.end.map { stamp($0, calendar) } ?? "en cours", $0.reason] },
            widths: [2, 2, 4]))

        var pumpRows: [[String]] = days.filter { $0.pump != nil || $0.discrepancies > 0 }.map { day in
            [shortDay(day.day, calendar), day.pump.map { fr($0.total, 1) } ?? "", day.pump?.pumpTotal.map { fr($0, 1) } ?? "",
             "\(day.discrepancies)", "\(day.corrections)"]
        }
        pumpRows += loop.discrepancyLines.map { [$0, "", "", "", ""] }
        pumpRows += loop.gaps.filter { $0.1.localizedCaseInsensitiveContains("pompe") }.map {
            ["\(stamp($0.0.start, calendar)) à \(stamp($0.0.end, calendar)) : \($0.1)", "", "", "", ""]
        }
        tables.append(Table(
            title: "Confirmé par la pompe",
            note: "Totaux lus dans la pompe, écarts trouvés par la vérification, corrections de l'insuline active et trous de lecture.",
            header: ["Jour ou événement", "Loop U", "Pompe U", "Écarts", "Corrigés"],
            rows: pumpRows,
            widths: [4, 1, 1, 0.8, 0.9]))

        tables.append(Table(
            title: "Repas annoncés, détectés, non saisis",
            note: "Annoncés : « Je mange » (par type). Détectés : par Loop. Non saisis : détectés sans repas saisi.",
            header: ["Jour", "Annoncés", "Détectés", "Non saisis"],
            rows: days.filter { !$0.announcedByType.isEmpty || $0.detectedMeals > 0 || $0.unloggedMeals > 0 }.map { day in
                let kinds = CareAnnouncedMealType.allCases.compactMap { type in
                    day.announcedByType[type].map { "\($0) \(type.label.lowercased())" }
                }
                return [shortDay(day.day, calendar), kinds.isEmpty ? "0" : kinds.joined(separator: ", "), "\(day.detectedMeals)", "\(day.unloggedMeals)"]
            },
            widths: [1.6, 4, 1, 1]))

        tables.append(Table(title: "Réglages en vigueur", header: ["Réglage", "Valeur"], rows: therapyRows(loop.settingsNow), widths: [2, 3]))

        tables.append(Table(
            title: "Changements de réglages",
            header: ["Date", "Changement"],
            rows: loop.settingsChanges.sorted { $0.date < $1.date }.map { [stamp($0.date, calendar), $0.text] },
            widths: [2, 6]))

        tables.append(Table(
            title: "Pilotage de la pompe",
            note: "Mode de boucle, algorithme, et qui commandait la pompe (Loop ou PDM).",
            header: ["Début", "Fin", "Mode et algorithme", "Aux commandes"],
            rows: loop.pilotPeriods.sorted { $0.start < $1.start }.map {
                [stamp($0.start, calendar), stamp($0.end, calendar), $0.label, $0.label.contains("PDM") ? "PDM" : "Loop"]
            },
            widths: [2, 2, 3, 1.4]))

        var events: [(Date?, String)] = loop.patchChanges.map { ($0, "Changement de patch") }
            + loop.sensorChanges.map { ($0, "Changement de capteur") }
            + loop.aperos.map { ($0, "Apéro noté") }
            + loop.pumpAlarmLines.map { (nil, "Pompe : \($0)") }
            + loop.alertLines.map { (nil, "Alerte : \($0)") }
        events.sort { ($0.0 ?? .distantFuture) < ($1.0 ?? .distantFuture) }
        tables.append(Table(
            title: "Événements",
            note: "Patchs, capteurs, alarmes de la pompe lisibles, apéros, alertes importantes.",
            header: ["Date", "Événement"],
            rows: events.map { [$0.0.map { stamp($0, calendar) } ?? "", $0.1] },
            widths: [2, 6]))

        var limits = loop.limits.map { [$0] }
        limits += loop.gaps.map { ["\($0.1) : du \(stamp($0.0.start, calendar)) au \(stamp($0.0.end, calendar))"] }
        // Trous réels du capteur : lus avec toutes les mesures, les périodes suspectes sont dites à part.
        let sensor = inputs.review.readings.filter { $0.source.isSensor && interval.contains($0.date) }
        limits += inputs.review.settings.suspectIntervals.sorted { $0.start < $1.start }.compactMap { suspect in
            suspect.intersection(with: interval).flatMap { part in
                part.duration > 0 ? ["Capteur jugé suspect, exclu des statistiques : du \(stamp(part.start, calendar)) au \(stamp(part.end, calendar))"] : nil
            }
        }
        limits += sensorGaps(sensor, interval: interval).map {
            ["Période sans capteur : du \(stamp($0.start, calendar)) au \(stamp($0.end, calendar)) (\(duration(minutes: $0.duration / 60)))"]
        }
        tables.append(Table(title: "Limites du rapport", header: ["Limite"], rows: limits, widths: [1]))
        return tables.filter { !$0.rows.isEmpty }
    }

    /// Périodes de plus de 2 h sans mesure du capteur.
    static func sensorGaps(_ sensor: [GlucoseReading], interval: DateInterval) -> [DateInterval] {
        let dates = ([interval.start] + sensor.map(\.date) + [interval.end]).sorted()
        return zip(dates, dates.dropFirst()).compactMap { a, b in
            b.timeIntervalSince(a) > 2 * 3600 ? DateInterval(start: a, end: b) : nil
        }
    }

    private static func therapyRows(_ t: LoopTherapy) -> [[String]] {
        func hour(_ minutes: Int) -> String { String(format: "%d h %02d", minutes / 60, minutes % 60) }
        var rows: [[String]] = []
        if !t.basal.isEmpty { rows.append(["Basale programmée", t.basal.map { "\(hour($0.startMinutes)) : \(fr($0.unitsPerHour, 2)) U/h" }.joined(separator: " ; ")]) }
        if let ratios = t.carbRatios, !ratios.isEmpty {
            rows.append(["Ratio glucides", ratios.map { "\(hour($0.startMinutes)) : \(fr($0.gramsPerUnit, 1)) g/U" }.joined(separator: " ; ")])
        }
        if let v = t.sensitivity { rows.append(["Sensibilité", "\(fr(v, 0)) mg/dL par U"]) }
        if let v = t.target { rows.append(["Cible", "\(fr(v, 0)) mg/dL"]) }
        if let v = t.preMealTarget { rows.append(["Cible avant repas", "\(fr(v, 0)) mg/dL"]) }
        if let v = t.workoutTarget { rows.append(["Cible pendant le sport", "\(fr(v, 0)) mg/dL"]) }
        if let v = t.suspendThreshold { rows.append(["Seuil de suspension", "\(fr(v, 0)) mg/dL"]) }
        if let v = t.maxBolus { rows.append(["Bolus maximum", "\(fr(v, 1)) U"]) }
        if let v = t.maxBasalRate { rows.append(["Basale maximum", "\(fr(v, 2)) U/h"]) }
        return rows
    }

    /// Les mêmes ajouts en Markdown, pour l'IA.
    static func loopMarkdown(_ inputs: ReportInputs, period: ReportPeriod, now: Date, calendar: Calendar) -> [String] {
        guard let loop = inputs.loop, inputs.review.settings.tracksGlucose else { return [] }
        let interval = period.interval(now: now, calendar: calendar)
        var out: [String] = []
        let charts = MedicalExport.charts(inputs, period: period, now: now, calendar: calendar)
        let lines = synthesis(charts, calendar: calendar)
        if !lines.isEmpty {
            out += ["### Synthèse en une minute", ""] + lines.map { "- " + $0.replacingOccurrences(of: "\n", with: " ; ") } + [""]
        }
        for table in loopTables(inputs, loop: loop, interval: interval, calendar: calendar) {
            out += ["### \(table.title)", ""]
            if !table.note.isEmpty { out += [table.note, ""] }
            out.append("| " + table.header.joined(separator: " | ") + " |")
            out.append("|" + table.header.map { _ in " --- " }.joined(separator: "|") + "|")
            out += table.rows.map { "| " + $0.map { $0.replacingOccurrences(of: "|", with: "/") }.joined(separator: " | ") + " |" }
            out.append("")
        }
        return out
    }
}
