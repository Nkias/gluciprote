// V106 lot D : ligne « couverts, actifs, écart », prévision à 1 h, 2 h et 4 h et mention de réajustement.
// Lecture seule : cet écran n'envoie jamais de dose. Le bouton ouvre seulement l'écran Bolus de Loop, où Loop
// calcule, verrouille et demande Face ID.
import SwiftUI

struct DashboardCoverageSection: View {
    @Environment(Store.self) private var store
    @Environment(\.loopBridge) private var loop
    /// Données vivantes du tableau de bord : la lecture est refaite à chaque relecture (toutes les minutes).
    let live: DashboardLive
    @State private var info: CoverageInfo?
    /// Faux tant que Loop n'a pas encore répondu une première fois.
    @State private var read = false

    var body: some View {
        // Sans Loop (Gluciprote seule) : ni insuline active de Loop ni écran Bolus, donc pas de section.
        if let loop {
            Section {
                CoverageContent(info: info, read: read) { loop.presentCorrectionBolus() }
                    .task(id: live.now) {
                        let answer = await loop.coverageInfo(Self.request(store: store, loop: loop, now: .now))
                        guard !Task.isCancelled else { return }
                        info = answer
                        read = true
                    }
            } header: {
                Text("Couverture des glucides")
            } footer: {
                Text(Self.footer(pilot: ForecastPilot(id: loop.pumpPilotAlgorithmID).label))
            }
        }
    }

    static func footer(pilot: String) -> String {
        "Glucides couverts : ton insuline active multipliée par ton rapport glucides de cette heure. Prévision : celle de \(pilot), qui suit tes réglages. Le tableau de bord n'envoie jamais d'insuline : le bouton ouvre l'écran Bolus de Loop."
    }

    /// Ce que le tableau de bord sait, en mg/dL, pour le calcul fait dans Loop. `points` : prévision de l'algorithme
    /// qui pilote, dans l'unité affichée. `errors` : écarts mesurés du journal des prévisions (mg/dL).
    static func request(readings: [GlucoseReading], points: [GlucoseForecast.Point],
                        errors: [(minutes: Int, error: Double)], settings: Settings, now: Date) -> CoverageRequest {
        let unit = settings.glucoseUnit
        let reading = readings.filter { $0.source.isSensor && $0.date <= now }.max { $0.date < $1.date }
        return CoverageRequest(
            glucose: reading?.mgdl, glucoseDate: reading?.date,
            forecast: points.map { (date: $0.date, mgdl: $0.value / unit.fromMgdl) },
            measuredErrors: Dictionary(errors.map { ($0.minutes, $0.error) }, uniquingKeysWith: { first, _ in first }),
            rangeLow: settings.rangeLow / unit.fromMgdl, rangeHigh: settings.rangeHigh / unit.fromMgdl,
            unitFactor: unit.fromMgdl, unitLabel: unit.label, unitDigits: unit.fractionDigits)
    }

    /// La même demande, avec la courbe entière de l'algorithme qui pilote (celle du graphe de prévision, sans la
    /// coupe à 3 h, pour l'échéance de 4 h) et les écarts mesurés du journal.
    @MainActor
    static func request(store: Store, loop: GlucoprotLoopBridge?, now: Date) -> CoverageRequest {
        let points = PilotForecastSection.curve(loop: loop, readings: store.glucoseReadings, meals: store.meals,
                                                settings: store.settings, now: now).points ?? []
        return request(readings: store.glucoseReadings, points: points, errors: ForecastCone.errors(store.forecastJournal),
                       settings: store.settings, now: now)
    }
}

/// Contenu de la carte, sans dépendance à Loop (mesuré par le banc de pile). Une seule ligne de liste.
struct CoverageContent: View {
    let info: CoverageInfo?
    /// Faux tant que Loop n'a pas encore été interrogé.
    var read = true
    let openBolus: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let info {
                if let line = info.line {
                    Text(line).font(.subheadline)
                }
                if !info.horizons.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(info.horizons, id: \.self) { Text($0) }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                Text(info.verdict).font(.subheadline.weight(.semibold))
                if let suggestion = info.suggestion {
                    Text(suggestion).font(.footnote)
                }
                ForEach(info.notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                if info.offersBolusScreen {
                    Button(action: openBolus) {
                        Text("Ouvrir l'écran Bolus").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Text(read ? "Indisponible : Loop ne répond pas." : "Lecture en cours.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
