import Foundation

// Page Alertes (v100, point 10) : liste en lecture des alertes qui existent et de ce qui les déclenche. Logique pure :
// chaque seuil est lu dans la constante du code qui l'applique (`GlucoseForecast`, `IslandRules`, `HealthAlerts`,
// `AlertMonitor`, `HypoGuard` par le pont), jamais recopié ici. Aucune alerte n'est créée ni modifiée.

/// Une règle de la garde anti-hypo de Loop, décrite par Loop (`HypoGuard`, LoopV4Kit que GlucoprotKit n'importe pas).
public struct HypoGuardRuleLine: Equatable, Sendable {
    public let title: String
    public let detail: String

    public init(title: String, detail: String) {
        self.title = title
        self.detail = detail
    }
}

/// Une alerte de la liste « Alertes programmées ».
struct ScheduledAlertLine: Identifiable, Equatable {
    let id: String
    let title: String
    /// Ce qui la déclenche, avec les seuils réels du code.
    let trigger: String
    /// Sonne aussi en mode « Essentielles » (même classement que `LoopAlertsMute.isEssential` et `AlertsCatalog`).
    let ringsInEssential: Bool
}

/// Un seuil de la liste « Seuils d'alerte » : sa valeur et l'endroit où il se règle.
struct AlertThresholdLine: Identifiable, Equatable {
    let id: String
    let title: String
    let value: String
    /// « Réglable ici », « Fixe dans le code »… : une seule source de vérité par seuil.
    let where_: String
}

enum AlertsOverview {
    /// Valeur en mg/dL, sans décimale (tous les seuils du code sont en mg/dL).
    static func mgdl(_ value: Double) -> String { "\(Int(value.rounded())) mg/dL" }

    /// Débit en mg/dL par minute, une décimale au plus.
    static func perMinute(_ value: Double) -> String {
        let text = value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",")
        return "\(text) mg/dL par minute"
    }

    static func hours(_ minutes: Double) -> String { "\(Int((minutes / 60).rounded())) h" }

    /// Seuil d'hypoglycémie de toutes les alertes de Gluciprote : `GlucoseUnit.hypoThreshold` en mg/dL.
    static var hypoMgdl: Double { GlucoseUnit.mgdl.hypoThreshold }

    // MARK: - Alertes programmées

    /// Toutes les alertes de glycémie de Gluciprote et de l'îlot, plus la garde de Loop décrite par `guardRules`.
    /// L'ordre va du plus urgent au moins urgent.
    static func scheduledAlerts(guardRules: [HypoGuardRuleLine]) -> [ScheduledAlertLine] {
        let horizon = hours(GlucoseForecast.horizonMinutes)
        var lines: [ScheduledAlertLine] = guardRules.enumerated().map { index, rule in
            // La garde sonne toujours : elle fait partie des alertes gardées par la coupure et par « Essentielles ».
            ScheduledAlertLine(id: "guard.\(index)", title: "Garde anti-hypo de Loop : \(rule.title)",
                               trigger: rule.detail, ringsInEssential: true)
        }
        lines += [
            ScheduledAlertLine(
                id: "hypoNow", title: "Hypoglycémie",
                trigger: "Dernière mesure du capteur sous \(mgdl(hypoMgdl)).",
                ringsInEssential: LoopAlertsMute.isEssential(.hypoNow)),
            ScheduledAlertLine(
                id: "hypo", title: "Risque d'hypo",
                trigger: "La prévision passe sous \(mgdl(hypoMgdl)) dans les \(horizon) qui viennent.",
                ringsInEssential: LoopAlertsMute.isEssential(.hypo)),
            ScheduledAlertLine(
                id: "fastFall", title: "Baisse anormalement rapide",
                trigger: "Baisse d'au moins \(perMinute(GlucoseForecast.fastFallTrend)) que les repas et l'insuline n'expliquent pas "
                    + "(écart d'au moins \(perMinute(GlucoseForecast.fastFallUnexplained))), ou d'au moins "
                    + "\(perMinute(GlucoseForecast.fastFallAbsolute)) quoi qu'il en soit.",
                ringsInEssential: LoopAlertsMute.isEssential(.fastFall)),
            ScheduledAlertLine(
                id: "hyper", title: "Hyperglycémie ou risque d'hyper",
                trigger: "La prévision dépasse \(mgdl(GlucoseForecast.hyperMgdl)) dans les \(horizon) qui viennent.",
                ringsInEssential: LoopAlertsMute.isEssential(.hyper)),
            ScheduledAlertLine(
                id: "pumpFailure", title: "Possible panne de pompe ou de cathéter",
                trigger: "Glycémie très haute et toujours en hausse, ou correction sans effet (règle de MealWatch).",
                ringsInEssential: LoopAlertsMute.isEssential(.pumpFailure)),
            ScheduledAlertLine(
                id: "island.low", title: "Îlot : glycémie basse",
                trigger: "Glycémie à \(mgdl(IslandRules.lowEntry)) ou moins, jusqu'au retour au-dessus de \(mgdl(IslandRules.lowExit)).",
                ringsInEssential: true),
            ScheduledAlertLine(
                id: "island.high", title: "Îlot : glycémie haute",
                trigger: "Glycémie au-dessus de \(mgdl(IslandRules.highEntry)), jusqu'au retour à \(mgdl(IslandRules.highExit)) ou moins.",
                ringsInEssential: true),
            ScheduledAlertLine(
                id: "aboveExpected", title: "Trop haut après le repas",
                trigger: "Au contrôle prévu après un repas, glycémie au-dessus du haut de la plage cible (réglable ci-dessus).",
                ringsInEssential: LoopAlertsMute.isEssential(.aboveExpected)),
            ScheduledAlertLine(
                id: "fastRise", title: "Hausse anormalement rapide",
                trigger: "Hausse d'au moins \(perMinute(GlucoseForecast.fastRiseTrend)) que les repas et l'insuline n'expliquent pas "
                    + "(écart d'au moins \(perMinute(GlucoseForecast.fastRiseUnexplained))), ou d'au moins "
                    + "\(perMinute(GlucoseForecast.fastRiseAbsolute)) quoi qu'il en soit.",
                ringsInEssential: LoopAlertsMute.isEssential(.fastRise)),
            ScheduledAlertLine(
                id: "health", title: "Alertes santé de la montre",
                trigger: "Cœur au repos de \(Int(HealthAlerts.restingMargin)) battements par minute au-dessus de la moyenne de "
                    + "\(HealthAlerts.baselineDays) jours pendant \(HealthAlerts.restingDays) jours, oxygène sous "
                    + "\(Int(HealthAlerts.oxygenFloor)) % pendant \(HealthAlerts.oxygenNights) nuits, ou événement cardiaque. "
                    + "Une notification par jour au plus.",
                ringsInEssential: false),
        ]
        return lines
    }

    // MARK: - Seuils

    /// Les seuils en lecture : valeur et endroit où elle se règle. Les deux limites de la plage cible, seules réglables
    /// ici, sont des lignes de saisie à part dans la page.
    static func fixedThresholds(guardRules: [HypoGuardRuleLine]) -> [AlertThresholdLine] {
        var lines: [AlertThresholdLine] = [
            AlertThresholdLine(id: "hypo", title: "Hypoglycémie", value: mgdl(hypoMgdl), where_: "Fixe dans le code"),
            AlertThresholdLine(id: "hyper", title: "Hyper prévue", value: mgdl(GlucoseForecast.hyperMgdl), where_: "Fixe dans le code"),
            AlertThresholdLine(id: "island.low", title: "Îlot : glycémie basse",
                               value: "\(mgdl(IslandRules.lowEntry)), fin à \(mgdl(IslandRules.lowExit))", where_: "Fixe dans le code"),
            AlertThresholdLine(id: "island.high", title: "Îlot : glycémie haute",
                               value: "\(mgdl(IslandRules.highEntry)), fin à \(mgdl(IslandRules.highExit))", where_: "Fixe dans le code"),
            AlertThresholdLine(id: "night", title: "Hypo la nuit : son toujours actif sous",
                               value: mgdl(AlertMonitor.nightFloor), where_: "Fixe dans le code"),
        ]
        lines += guardRules.enumerated().map { index, rule in
            AlertThresholdLine(id: "guard.\(index)", title: "Garde anti-hypo : \(rule.title)", value: rule.detail,
                               where_: "Choix de l'utilisateur, lecture seule")
        }
        return lines
    }

    /// Les limites de l'Activité en direct servent aux couleurs de l'écran verrouillé : elles n'ont aucun lien avec les
    /// alertes ci-dessus, mais l'utilisateur les cherche ici (v100, point 10).
    static let liveActivityNote = "Les limites haute et basse de l'Activité en direct ne servent qu'aux couleurs de l'écran verrouillé : elles ne déclenchent aucune alerte."

    /// « Plage cible » : bas et haut valides (le bas sous le haut, tous deux positifs). Sert à refuser une saisie absurde.
    static func isValidRange(low: Double, high: Double) -> Bool {
        low > 0 && high > low
    }
}
