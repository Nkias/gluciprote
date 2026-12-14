import SwiftUI

/// Dessin d'une page « journée » du rapport (v98, spec 2.5) : cinq panneaux empilés sur le même axe de 24 h
/// (repères toutes les 3 h), nuit de 0 h à 6 h grisée sur tous, légende en bas. Couleurs de `MedicalPDF.Ink`.
struct DayPanelsPage: View {
    let panels: DayPanels
    let firstName: String

    private typealias Ink = MedicalPDF.Ink
    private let labelWidth: CGFloat = 58
    private let axisHeight: CGFloat = 14
    /// Hauteurs des panneaux a à e, et espace entre eux.
    private let heights: [CGFloat] = [210, 100, 100, 46, 38]
    private let gap: CGFloat = 8

    static func originColor(_ origin: CareBolusOrigin) -> Color {
        switch origin {
        case .user: Ink.bolus
        case .loopCorrection: Ink.accent
        case .autoMeal: Ink.protein
        case .announcedMeal: Ink.carbs
        case .declared: Ink.muted
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Canvas { context, size in draw(&context, size: size) }
                .frame(height: heights.reduce(0, +) + gap * 4 + axisHeight)
            legend
        }
    }

    // MARK: Dessin

    private func draw(_ context: inout GraphicsContext, size: CGSize) {
        let plotX = labelWidth
        let plotW = size.width - labelWidth - 4
        let dayStart = panels.day
        func x(_ date: Date) -> CGFloat {
            plotX + CGFloat(min(max(date.timeIntervalSince(dayStart) / 86_400, 0), 1)) * plotW
        }
        var top: CGFloat = 0
        var rects: [CGRect] = []
        for height in heights {
            rects.append(CGRect(x: plotX, y: top, width: plotW, height: height))
            top += height + gap
        }
        let titles = ["Glycémie\nmg/dL", "Basale\nU/h", "Bolus\nU", "Glucides", "Pilotage"]

        for (index, rect) in rects.enumerated() {
            context.fill(Path(rect), with: .color(.white))
            // Nuit grisée sur tous les panneaux.
            let nightRect = CGRect(x: x(panels.night.start), y: rect.minY, width: x(panels.night.end) - x(panels.night.start), height: rect.height)
            context.fill(Path(nightRect), with: .color(Ink.muted.opacity(0.14)))
            // Repères toutes les 3 h.
            for hour in stride(from: 0, through: 24, by: 3) {
                let gx = plotX + CGFloat(hour) / 24 * plotW
                var line = Path()
                line.move(to: CGPoint(x: gx, y: rect.minY)); line.addLine(to: CGPoint(x: gx, y: rect.maxY))
                context.stroke(line, with: .color(Ink.rule), lineWidth: 0.4)
            }
            context.stroke(Path(rect), with: .color(Ink.rule), lineWidth: 0.6)
            context.draw(Text(titles[index]).font(.system(size: 7.5, weight: .semibold)).foregroundColor(Ink.text),
                         at: CGPoint(x: 2, y: rect.minY + 4), anchor: .topLeading)
        }
        // Axe des heures sous le dernier panneau.
        for hour in stride(from: 0, through: 24, by: 3) {
            context.draw(Text("\(hour) h").font(.system(size: 7)).foregroundColor(Ink.muted),
                         at: CGPoint(x: plotX + CGFloat(hour) / 24 * plotW, y: rects[4].maxY + 2), anchor: .top)
        }

        drawGlucose(&context, rect: rects[0], x: x)
        drawBasal(&context, rect: rects[1], x: x)
        drawBoluses(&context, rect: rects[2], x: x)
        drawCarbs(&context, rect: rects[3], x: x)
        drawBands(&context, rect: rects[4], x: x)
    }

    private func drawGlucose(_ context: inout GraphicsContext, rect: CGRect, x: (Date) -> CGFloat) {
        let all = panels.glucose.flatMap { $0 } + panels.forecasts.flatMap { $0 }
        let low = 40.0, high = max(300, ((all.map(\.value).max() ?? 300) / 50).rounded(.up) * 50)
        func y(_ v: Double) -> CGFloat { rect.maxY - CGFloat((min(max(v, low), high) - low) / (high - low)) * rect.height }
        // Bande cible 70-180, zones < 70 et > 250 teintées.
        context.fill(Path(CGRect(x: rect.minX, y: y(180), width: rect.width, height: y(70) - y(180))), with: .color(Ink.target.opacity(0.14)))
        context.fill(Path(CGRect(x: rect.minX, y: y(70), width: rect.width, height: rect.maxY - y(70))), with: .color(Ink.low.opacity(0.16)))
        if high > 250 {
            context.fill(Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: y(250) - rect.minY)), with: .color(Ink.veryHigh.opacity(0.16)))
        }
        for level in [70.0, 180, 250] where level < high {
            context.draw(Text("\(Int(level))").font(.system(size: 6.5)).foregroundColor(Ink.muted),
                         at: CGPoint(x: rect.minX - 3, y: y(level)), anchor: .trailing)
        }
        for segment in panels.glucose {
            var path = Path()
            for (index, point) in segment.enumerated() {
                let p = CGPoint(x: x(point.date), y: y(point.value))
                if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            if segment.count == 1, let point = segment.first {
                context.fill(Path(ellipseIn: CGRect(x: x(point.date) - 1, y: y(point.value) - 1, width: 2, height: 2)), with: .color(Ink.text))
            }
            context.stroke(path, with: .color(Ink.text), lineWidth: 1.1)
        }
        for curve in panels.forecasts {
            var path = Path()
            for (index, point) in curve.enumerated() {
                let p = CGPoint(x: x(point.date), y: y(point.value))
                if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            context.stroke(path, with: .color(Ink.bolus), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        }
        if panels.glucose.isEmpty {
            context.draw(Text("Pas de mesure du capteur ce jour-là").font(.system(size: 8)).foregroundColor(Ink.muted),
                         at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
        }
    }

    private func drawBasal(_ context: inout GraphicsContext, rect: CGRect, x: (Date) -> CGFloat) {
        guard panels.hasLoopDetail else { return noLoop(&context, rect: rect) }
        let peak = max(1.5, (panels.deliveredBasal + panels.scheduledBasal).map(\.rate).max() ?? 1.5)
        let top = peak * 1.15
        func y(_ rate: Double) -> CGFloat { rect.maxY - 6 - CGFloat(min(rate, top) / top) * (rect.height - 6) }
        // Délivrée en aplat, coupée ou suspendue d'une autre teinte.
        for step in panels.deliveredBasal {
            let color: Color = switch step.kind {
            case .scheduled: Ink.basal
            case .temp: Ink.bolus.opacity(0.55)
            case .cut: Ink.low.opacity(0.7)
            case .suspended: Ink.veryLow.opacity(0.8)
            }
            let r = CGRect(x: x(step.start), y: y(step.rate), width: max(0.5, x(step.end) - x(step.start)), height: rect.maxY - 6 - y(step.rate))
            context.fill(Path(r), with: .color(color))
            if step.confirmed {
                var line = Path()
                line.move(to: CGPoint(x: x(step.start), y: rect.maxY - 3)); line.addLine(to: CGPoint(x: x(step.end), y: rect.maxY - 3))
                context.stroke(line, with: .color(Ink.target), lineWidth: 1.6)
            }
        }
        // Programmée en pointillé, par-dessus.
        var path = Path()
        for (index, step) in panels.scheduledBasal.enumerated() {
            let p = CGPoint(x: x(step.start), y: y(step.rate))
            if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
            path.addLine(to: CGPoint(x: x(step.end), y: y(step.rate)))
        }
        context.stroke(path, with: .color(Ink.text), style: StrokeStyle(lineWidth: 0.9, dash: [3, 2]))
        context.draw(Text(MedicalExport.fr(peak, 1)).font(.system(size: 6.5)).foregroundColor(Ink.muted),
                     at: CGPoint(x: rect.minX - 3, y: y(peak)), anchor: .trailing)
    }

    private func drawBoluses(_ context: inout GraphicsContext, rect: CGRect, x: (Date) -> CGFloat) {
        guard panels.hasLoopDetail else { return noLoop(&context, rect: rect) }
        let peak = max(2, panels.boluses.map(\.units).max() ?? 2)
        for bolus in panels.boluses {
            let h = CGFloat(bolus.units / peak) * (rect.height - 16)
            let bar = CGRect(x: x(bolus.date) - 1.5, y: rect.maxY - h, width: 3, height: h)
            context.fill(Path(bar), with: .color(Self.originColor(bolus.origin)))
            var label = MedicalExport.fr(bolus.units, 1)
            switch bolus.mark {
            case .confirmed: label += " ✓ pompe"
            case .discrepancy: label += " écart"
            case nil: break
            }
            context.draw(Text(label).font(.system(size: 6)).foregroundColor(bolus.mark == .discrepancy ? Ink.veryLow : Ink.text),
                         at: CGPoint(x: x(bolus.date), y: bar.minY - 1), anchor: .bottom)
        }
        context.draw(Text(MedicalExport.fr(peak, 1)).font(.system(size: 6.5)).foregroundColor(Ink.muted),
                     at: CGPoint(x: rect.minX - 3, y: rect.minY + 8), anchor: .trailing)
    }

    private func drawCarbs(_ context: inout GraphicsContext, rect: CGRect, x: (Date) -> CGFloat) {
        for mark in panels.carbs {
            let c = CGPoint(x: x(mark.date), y: rect.midY - 4)
            switch mark.kind {
            case .entered:
                context.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(Ink.carbs))
            case .announced:
                var diamond = Path()
                diamond.move(to: CGPoint(x: c.x, y: c.y - 5)); diamond.addLine(to: CGPoint(x: c.x + 5, y: c.y))
                diamond.addLine(to: CGPoint(x: c.x, y: c.y + 5)); diamond.addLine(to: CGPoint(x: c.x - 5, y: c.y)); diamond.closeSubpath()
                context.stroke(diamond, with: .color(Ink.carbs), lineWidth: 1.4)
            case .detected:
                context.stroke(Path(CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(Ink.protein), style: StrokeStyle(lineWidth: 1.2, dash: [2, 1.5]))
            }
            if let grams = mark.grams {
                context.draw(Text("\(MedicalExport.fr(grams, 0)) g").font(.system(size: 6)).foregroundColor(Ink.text),
                             at: CGPoint(x: c.x, y: c.y + 6), anchor: .top)
            }
        }
    }

    private func drawBands(_ context: inout GraphicsContext, rect: CGRect, x: (Date) -> CGFloat) {
        guard panels.hasLoopDetail else { return noLoop(&context, rect: rect) }
        for band in panels.bands {
            let color: Color = band.label.hasPrefix("Fermée") ? Ink.accent.opacity(0.35)
                : band.label.hasPrefix("Semi") ? Ink.high.opacity(0.45)
                : band.label.contains("PDM") ? Ink.muted.opacity(0.35) : Ink.rule
            let r = CGRect(x: x(band.start), y: rect.minY + 14, width: max(0.5, x(band.end) - x(band.start)), height: rect.height - 16)
            context.fill(Path(r), with: .color(color))
            context.stroke(Path(r), with: .color(Ink.rule), lineWidth: 0.4)
            if r.width > 36 {
                context.draw(Text(band.label).font(.system(size: 6.5)).foregroundColor(Ink.text), at: CGPoint(x: r.minX + 2, y: r.midY), anchor: .leading)
            }
        }
    }

    private func noLoop(_ context: inout GraphicsContext, rect: CGRect) {
        context.draw(Text("Pas de données de Loop ce jour-là").font(.system(size: 8)).foregroundColor(Ink.muted),
                     at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }

    // MARK: Légende

    private var legend: some View {
        let name = firstName.isEmpty ? "Moi" : firstName
        return VStack(alignment: .leading, spacing: 4) {
            Text("Légende").font(.system(size: 8, weight: .semibold))
            item([("Courbe du capteur", Ink.text, true), ("Prévision de Loop (2 h, pointillé)", Ink.bolus, false),
                  ("Cible 70-180", Ink.target.opacity(0.4), true), ("Sous 70", Ink.low.opacity(0.4), true), ("Au-dessus de 250", Ink.veryHigh.opacity(0.4), true)])
            item([("Basale délivrée", Ink.basal, true), ("Basale programmée (pointillé)", Ink.text, false), ("Temporaire", Ink.bolus.opacity(0.55), true),
                  ("Coupure", Ink.low.opacity(0.7), true), ("Suspension", Ink.veryLow.opacity(0.8), true), ("Trait vert : confirmé par la pompe", Ink.target, true)])
            item(CareBolusOrigin.allCases.map { ($0.label(firstName: name), Self.originColor($0), true) })
            Text("Glucides : disque orange = saisis, losange orange = annoncés (Je mange), carré violet pointillé = détectés par Loop. Bolus : « ✓ pompe » confirmé par la pompe, « écart » écart avec la pompe. Nuit de 0 h à 6 h grisée.")
                .font(.system(size: 7)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            item([("Fermée", Ink.accent.opacity(0.35), true), ("Semi-fermée", Ink.high.opacity(0.45), true), ("PDM", Ink.muted.opacity(0.35), true)])
        }
    }

    private func item(_ entries: [(String, Color, Bool)]) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 1.5).fill(entry.1).frame(width: 9, height: entry.2 ? 7 : 2)
                    Text(entry.0).font(.system(size: 7))
                }
            }
        }
    }
}
