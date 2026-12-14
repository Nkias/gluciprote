// Fenêtre commune des graphes de prévision : même passé et même futur sur tous les écrans (Gluciprote et Loop).
import Foundation

public enum ForecastWindow {
    /// Heures de passé du capteur affichées avant maintenant.
    public static let pastHours = 3
    /// Heures de prévision affichées après maintenant.
    public static let futureHours = 3

    /// Mesures du capteur de la fenêtre passée, dans l'unité affichée, de la plus ancienne à la plus récente.
    static func pastPoints(_ readings: [GlucoseReading], now: Date, unit: GlucoseUnit) -> [GlucoseForecast.Point] {
        let start = now.addingTimeInterval(-Double(pastHours) * 3600)
        return readings.filter { $0.source.isSensor && $0.date >= start && $0.date <= now && $0.mgdl.isFinite }
            .sorted { $0.date < $1.date }
            .map { GlucoseForecast.Point(date: $0.date, value: $0.value(in: unit)) }
    }
}
