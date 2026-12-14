// Cône d'incertitude du graphe 1 du Dashboard : l'erreur réelle mesurée par horizon dans le journal des prévisions,
// jamais un cône inventé. Fonctions pures : l'instant et les mesures sont passés en paramètres.
import Foundation

enum ForecastCone {
    /// Borne basse et haute de la prévision à une date, dans l'unité affichée.
    struct Band: Identifiable, Equatable {
        let date: Date
        let value: Double
        let low: Double
        let high: Double
        var id: Date { date }
    }

    /// Erreur absolue moyenne (mg/dL) des prévisions de glycémie, par horizon (minutes), pour les seuls horizons
    /// mesurés sur au moins `ForecastStats.recentMinimum` cas. Vide sinon : pas de cône.
    static func errors(_ entries: [ForecastEntry]) -> [(minutes: Int, error: Double)] {
        ForecastStats.horizons(entries.filter { $0.kind == .glucose })
            .filter { $0.count >= ForecastStats.recentMinimum && $0.meanAbsoluteError.isFinite }
            .map { (minutes: $0.minutes, error: $0.meanAbsoluteError) }
    }

    /// Erreur à `minutes` après le début de la prévision, interpolée entre horizons (0 au départ). nil au-delà du
    /// dernier horizon mesuré : le cône s'arrête là, sans extrapolation.
    static func error(at minutes: Double, errors: [(minutes: Int, error: Double)]) -> Double? {
        let known = errors.filter { $0.minutes > 0 }.sorted { $0.minutes < $1.minutes }
        guard minutes >= 0, let last = known.last, minutes <= Double(last.minutes) else { return nil }
        var previous = (minutes: 0.0, error: 0.0)
        for item in known {
            let current = (minutes: Double(item.minutes), error: item.error)
            if minutes <= current.minutes {
                let span = current.minutes - previous.minutes
                return previous.error + (current.error - previous.error) * (span > 0 ? (minutes - previous.minutes) / span : 1)
            }
            previous = current
        }
        return last.error
    }

    /// Bornes de chaque point de la prévision (prévision ± erreur de l'horizon). nil sans erreur mesurée.
    static func bands(points: [GlucoseForecast.Point], errors: [(minutes: Int, error: Double)],
                      unit: GlucoseUnit) -> [Band]? {
        guard let start = points.first?.date else { return nil }
        let result = points.compactMap { point -> Band? in
            let minutes = point.date.timeIntervalSince(start) / 60
            guard point.value.isFinite, let error = error(at: minutes, errors: errors) else { return nil }
            let margin = error * unit.fromMgdl
            return Band(date: point.date, value: point.value, low: point.value - margin, high: point.value + margin)
        }
        return result.isEmpty ? nil : result
    }

    /// « Dans 3 h : 142 mg/dL attendus (128 à 156). » avec la fourchette du cône ; « (—) » sans erreur mesurée à 3 h.
    /// nil si la prévision n'atteint pas l'échéance.
    static func sentence(points: [GlucoseForecast.Point], bands: [Band]?, now: Date, unit: GlucoseUnit) -> String? {
        let target = now.addingTimeInterval(Double(ForecastWindow.futureHours) * 3600)
        let valid = points.filter { $0.value.isFinite }
        guard let nearest = valid.min(by: { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }),
              abs(nearest.date.timeIntervalSince(target)) <= ForecastSentence.targetTolerance else { return nil }
        let digits = unit.fractionDigits
        var range = "—"
        if let band = bands?.first(where: { $0.date == nearest.date }) {
            range = "\(band.low.fr(digits)) à \(band.high.fr(digits))"
        }
        return "Dans \(ForecastWindow.futureHours) h : \(nearest.value.fr(digits)) \(unit.label) attendus (\(range))."
    }
}
