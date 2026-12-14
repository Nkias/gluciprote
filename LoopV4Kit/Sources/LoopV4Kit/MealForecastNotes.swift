import Foundation

// Textes de la carte d'un repas de l'onglet Fantôme (lot 11, point 1). La colonne « Fantôme » est la PRÉVISION
// calculée à l'ouverture de l'épisode avec SES glucides estimés et SES doses prévues, pas ce qui se serait passé :
// ces textes le disent, nomment l'origine de l'écart et signalent une hypo prévue. Fonctions pures.

public struct MealForecastNotes: Equatable, Sendable {
    /// Titre de colonne avec ses hypothèses : « Prévision du fantôme (avec 45,8 g et 7,4 U prévus) ».
    public var title: String
    /// Origine de l'écart entre la prévision et le réel ; nil si la prévision ne se compare pas.
    public var gapOrigin: String?
    /// « 7,4 U prévues, 1,7 U données, bloquées par glycémie < 90 » ; nil quand rien n'était prévu.
    public var doses: String?
    /// « Le fantôme prévoyait une hypo : 58 mg/dL à +180 min » ; nil sinon.
    public var hypo: String?
}

extension MealReview {
    /// Une dose donnée en dessous de cette part du plan est jugée « bloquée ».
    static let blockedShare = 0.5
    /// Écart de glucides jugé significatif entre l'estimation du fantôme et le repas saisi, en g.
    static let carbMargin = 10.0

    /// Notes de la carte. `given` : doses réellement données par le fantôme ; `blockers` : verrous nommés autour du repas.
    public static func notes(forecast f: MealForecast, review r: MealReviewResult, given: [PlannedDose],
                             blockers: [String]) -> MealForecastNotes {
        let planned = r.plannedUnits
        let givenUnits = given.reduce(0) { $0 + $1.units }
        return MealForecastNotes(
            title: "Prévision du fantôme (avec \(number(f.estimatedCarbs)) g et \(number(planned)) U prévus)",
            gapOrigin: gapOrigin(r, givenUnits: givenUnits, given: given, blockers: blockers),
            doses: dosesText(planned: planned, given: givenUnits, blockers: blockers),
            hypo: hypoText(f))
    }

    static func dosesText(planned: Double, given: Double, blockers: [String]) -> String? {
        guard planned > 0 || given > 0 else { return nil }
        var text = "\(number(planned)) U prévues, \(number(given)) U données"
        if given < planned * blockedShare, !blockers.isEmpty { text += ", bloquées par " + blockers.joined(separator: ", ") }
        return text
    }

    static func hypoText(_ f: MealForecast) -> String? {
        guard f.expectedIncludesMeal == true,
              let low = f.expectedGlucose.filter({ $0.mgdl.isFinite }).min(by: { $0.mgdl < $1.mgdl }),
              low.mgdl < lowLimit else { return nil }
        return "Le fantôme prévoyait une hypo : \(number(low.mgdl)) mg/dL à +\(number(low.minutes)) min."
    }

    /// D'où vient l'écart : glucides sous-estimés, doses bloquées, doses en retard, ou prévision elle-même fausse.
    static func gapOrigin(_ r: MealReviewResult, givenUnits: Double, given: [PlannedDose],
                          blockers: [String]) -> String? {
        guard let peakError = r.peakError else { return nil }
        guard abs(peakError) > peakMargin else { return "Écart faible : la prévision du fantôme était proche du réel." }
        var causes: [String] = []
        if let carbError = r.carbError, carbError > carbMargin {
            causes.append("glucides sous-estimés par le fantôme (\(number(r.plannedCarbs)) g estimés pour "
                          + "\(number(r.enteredCarbs ?? 0)) g mangés)")
        }
        if r.plannedUnits > 0, givenUnits < r.plannedUnits * blockedShare {
            causes.append(blockers.isEmpty ? "doses prévues non données"
                                           : "doses bloquées (" + blockers.joined(separator: ", ") + ")")
        }
        if let rise = r.riseStart, let first = given.map(\.date).min(),
           first.timeIntervalSince(rise) > delayMargin * 60 {
            causes.append("doses données après le début de la montée")
        }
        if causes.isEmpty { causes.append("prévision du fantôme elle-même fausse") }
        return "Origine de l'écart : " + causes.joined(separator: " ; ") + "."
    }
}
