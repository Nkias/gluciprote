// Écran Repas : barre et jauge de glycémie (sorti de MealView.swift).
import SwiftUI
import UserNotifications

/// « Dans la plage », « Haute »… à côté de la glycémie.
struct GlucoseStatusPill: View {
    let value: Double
    let settings: Settings

    var body: some View {
        let (text, foreground, background): (String, Color, Color) =
            value < settings.glucoseUnit.hypoThreshold ? ("Hypo", Theme.danger, Theme.dangerSoft)
            : value < settings.rangeLow ? ("Basse", Theme.warning, Theme.warningSoft)
            : value <= settings.rangeHigh ? ("Dans la plage", Theme.good, Theme.goodSoft)
            : ("Haute", Theme.warning, Theme.warningSoft)
        Pill(text: text, foreground: foreground, background: background)
    }
}

/// Barre qui situe la glycémie : sous la plage, dans la plage cible, au-dessus.
struct GlucoseGauge: View {
    let value: Double
    let settings: Settings

    var body: some View {
        let low = settings.rangeLow, high = settings.rangeHigh
        let digits = settings.glucoseUnit.fractionDigits

        VStack(spacing: 4) {
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        Theme.dangerSoft.frame(width: width * fraction(low))
                        Theme.goodSoft.frame(width: width * (fraction(high) - fraction(low)))
                        Theme.warningSoft
                    }
                    .clipShape(Capsule())
                    .frame(height: 8)
                    Circle()
                        .fill(Color.primary)
                        .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 3))
                        .frame(width: 18, height: 18)
                        .offset(x: width * fraction(value) - 9)
                }
                .frame(height: 18)
            }
            .frame(height: 18)
            HStack {
                Text(low.fr(digits))
                Spacer()
                Text("Cible \(settings.targetGlucose.fr(digits))")
                Spacer()
                Text(high.fr(digits))
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Glycémie \(value.fr(digits)), plage \(low.fr(digits)) à \(high.fr(digits))")
    }

    /// Position sur la barre, de 0 à 1. Échelle : de la moitié du seuil bas à la plage haute
    /// augmentée de 60 % de la largeur de la plage.
    private func fraction(_ x: Double) -> Double {
        let low = settings.rangeLow, high = settings.rangeHigh
        let minimum = low / 2, maximum = high + (high - low) * 0.6
        return min(max((x - minimum) / (maximum - minimum), 0), 1)
    }
}

/// Suit si la vue est visible dans la liste qui défile (iOS 18 et plus). Avant, seule l'apparition de la ligne entière
/// compte (onAppear / onDisappear de la ligne).
struct ScrollVisibility: ViewModifier {
    @Binding var visible: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
        } else {
            content
        }
    }
}

/// Glycémie du capteur, gardée en haut de l'écran Repas quand la carte Glycémie sort par le défilement. Suit chaque
/// nouvelle mesure ; même mesure que la ligne Capteur de la carte (la plus récente, de moins de 15 min) : au-delà,
/// aucune valeur n'est affichée. L'âge passe en orange au-delà de 10 min.
struct StickyGlucoseBar: View {
    @Environment(Store.self) private var store
    @Environment(LibreService.self) private var libre
    /// Capteur déclaré défaillant : la barre montre la dernière mesure au doigt, jamais le capteur.
    var sensorFaulty = false
    var manualGlucose: Double?
    var manualAt: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let settings = store.settings
            Group {
                if sensorFaulty {
                    if let manualGlucose, let manualAt {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("Au doigt")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(manualGlucose.fr(settings.glucoseUnit.fractionDigits))
                                .font(.system(size: 28, weight: .heavy, design: .rounded))
                                .fixedSize()
                            Text(settings.glucoseUnit.label)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.muted)
                            Spacer(minLength: 8)
                            Text(manualAt.formatted(date: .omitted, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            GlucoseStatusPill(value: manualGlucose, settings: settings)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    } else {
                        Label("Capteur déclaré défaillant : saisis ta glycémie au doigt ci-dessous", systemImage: "hand.point.up.left")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if let reading = BolusPreview.freshReading(store: store.glucoseReadings, libre: libre.current?.reading,
                                                           now: context.date) {
                    let value = reading.value(in: settings.glucoseUnit)
                    let minutes = Int(context.date.timeIntervalSince(reading.date) / 60)
                    // Flèche de tendance : celle du capteur si elle est connue, sinon calculée sur les 10 à 20 dernières minutes.
                    let sensorArrow = libre.current.map { abs($0.reading.date.timeIntervalSince(reading.date)) < 120 ? $0.trendArrow : "" } ?? ""
                    let arrow = sensorArrow.isEmpty ? GlucoseTrendArrow.arrow(for: reading, in: store.glucoseReadings) : sensorArrow
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Capteur")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(value.fr(settings.glucoseUnit.fractionDigits))
                            .font(.system(size: 28, weight: .heavy, design: .rounded))
                            .fixedSize()   // jamais coupée en « 15 » puis « 0 » (iPhone 13)
                        Text(settings.glucoseUnit.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.muted)
                        if !arrow.isEmpty {
                            Text(arrow)
                                .font(.system(size: 26, weight: .heavy, design: .rounded))
                                .fixedSize()
                                .accessibilityLabel(GlucoseTrendArrow.spoken(arrow))
                        }
                        Spacer(minLength: 8)
                        Text(minutes < 1 ? "à l'instant" : "il y a \(minutes) min")
                            .font(.caption)
                            .foregroundStyle(minutes > 10 ? .orange : .secondary)
                        GlucoseStatusPill(value: value, settings: settings)
                    }
                    // Écran étroit : les textes autour rétrécissent, la glycémie garde sa taille.
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                } else {
                    Label("Capteur : pas de mesure récente", systemImage: "sensor.tag.radiowaves.forward")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .combine)
        }
    }
}

/// Flèche de tendance calculée d'après les mesures : pente entre la mesure affichée et une mesure du capteur prise
/// 8 à 20 min plus tôt. Mêmes seuils que les capteurs : 1 mg/dL par minute, 2 pour une variation rapide.
enum GlucoseTrendArrow {
    static func arrow(for reading: GlucoseReading, in readings: [GlucoseReading]) -> String {
        let earlier = readings.filter { $0.source.isSensor }
            .filter { (480...1200).contains(reading.date.timeIntervalSince($0.date)) }
            .min { abs(reading.date.timeIntervalSince($0.date) - 600) < abs(reading.date.timeIntervalSince($1.date) - 600) }
        guard let earlier else { return "" }
        let minutes = reading.date.timeIntervalSince(earlier.date) / 60
        let rate = (reading.value(in: .mgdl) - earlier.value(in: .mgdl)) / minutes
        guard rate.isFinite else { return "" }
        switch rate {
        case 2...: return "↑"
        case 1..<2: return "↗"
        case ..<(-2): return "↓"
        case (-2)...(-1): return "↘"
        default: return "→"
        }
    }

    static func spoken(_ arrow: String) -> String {
        switch arrow {
        case "↑": "en hausse rapide"
        case "↗": "en hausse"
        case "↓": "en baisse rapide"
        case "↘": "en baisse"
        default: "stable"
        }
    }
}
