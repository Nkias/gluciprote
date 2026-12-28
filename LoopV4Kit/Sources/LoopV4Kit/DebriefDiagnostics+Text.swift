// Diagnostic du débrief : textes du rapport et de l’export (sorti de DebriefDiagnostics.swift).
import Foundation

extension DebriefDiagnostics {
    // MARK: - Texte (rapport de 22 h et export)

    /// Section « Qualité des données », en tête du rapport.
    public func qualityLines() -> [String] {
        var lines = ["## Qualité des données"]
        for c in checks {
            lines.append("- \(c.state.rawValue) | \(c.name) : \(c.detail)")
        }
        if blockingFailure {
            lines.append("ATTENTION : au moins un contrôle est KO. Les données ne permettent pas de juger les "
                         + "réglages : le signaler, ne rien inventer, répondre {\"changes\":[]}.")
        }
        return lines
    }

    /// Sections détaillées : repas saisis, montées, trous, verrous, heures habituelles, effet du rejeu.
    public func detailLines() -> [String] {
        func n(_ v: Double?) -> String { v.map { $0.isFinite ? MealReview.number($0) : "?" } ?? "—" }
        var lines: [String] = []
        lines.append("## Repas saisis du jour (statut et raison)")
        if enteredMeals.isEmpty { lines.append("Aucun repas saisi.") }
        for m in enteredMeals {
            var line = "- \(m.moment) saisi à \(m.time) | glucides saisis \(n(m.enteredCarbs)) g, estimation basse du fantôme "
                + "\(n(m.ghostLowEstimate)) g (pas d'estimation haute) | insuline réelle connue de Loop de −30 à +60 min \(n(m.realUnits)) U"
                + " | heure habituelle \(m.usualTime ?? "—") | \(m.status.rawValue) : \(m.reason)"
            if m.status != .detected, let slope = m.maxSlope15 {
                line += " | pente max 15 min \(Self.slope(slope)) à \(m.maxSlopeTime ?? "—"), seuil \(Self.slope(m.threshold)) (\(m.thresholdParameter ?? "—")), "
                    + "fenêtre habituelle : \(m.inUsualWindow == true ? "oui" : "non")"
            }
            if !m.locks.isEmpty { line += " | verrous dans ± 60 min : \(m.locks.joined(separator: ", "))" }
            lines.append(line)
        }
        if !falseDetections.isEmpty {
            lines.append("Fausses détections (aucun repas saisi à ± 60 min) : "
                         + falseDetections.map { "\($0.time) (\(n($0.estimatedCarbs)) g estimés)" }.joined(separator: ", "))
        }
        lines.append("")
        lines.append("## Montées de plus de \(n(Self.riseDelta)) mg/dL en \(n(Self.riseMinutes)) min")
        if rises.isEmpty { lines.append("Aucune.") }
        for r in rises {
            lines.append("- \(r.from) → \(r.to) : \(n(r.fromGlucose)) → \(n(r.toGlucose)) mg/dL | repas saisi : "
                         + (r.enteredMeal ?? "AUCUN") + " | \(r.result)")
            for t in r.loops {
                lines.append("  - \(t.time) | glycémie \(n(t.glucose)) | pente 15 min \(Self.slope(t.slope15)) | seuil \(Self.slope(t.threshold)) | "
                             + "fenêtre \(t.inUsualWindow ? "oui" : "non") | " + (t.locks.isEmpty ? "" : "verrous \(t.locks.joined(separator: ", ")) | ")
                             + t.result)
            }
        }
        lines.append("")
        lines.append("## Trous de données (plus de \(n(Self.gapMinutes)) min)")
        if gaps.isEmpty { lines.append("Aucun.") }
        for g in gaps { lines.append("- \(g.kind) : \(g.from) → \(g.to) (\(n(g.minutes)) min)") }
        lines.append("")
        lines.append("## Verrous : légende")
        for l in lockLegend { lines.append("- \(l.code) \(l.name) : se déclenche si \(l.trigger) ; bloque \(l.blocks)") }
        lines.append("- Petit-déjeuner manuel : " + (manualBreakfast.applies
            ? "s'applique ce jour (\(manualBreakfast.reason ?? "")) ; moment déclaré manuel : breakfast ; dans sa fenêtre "
                + "\(manualBreakfast.window ?? "—") la détection, le pré-bolus et les doses du petit-déjeuner sont désactivés"
            : "ne s'applique pas ce jour (samedi, dimanche et vacances seulement) ; quand elle s'applique, elle désactive "
                + "la détection, le pré-bolus et les doses du petit-déjeuner dans sa fenêtre"))
        lines.append("")
        lines.append("## Verrous actifs : valeur mesurée contre le seuil (plages de boucles)")
        if lockPeriods.isEmpty { lines.append("Aucun verrou actif.") }
        for p in lockPeriods {
            let threshold = lockedLoops.first { $0.code == p.code }?.threshold ?? ""
            lines.append("- \(p.code) de \(p.from) à \(p.to) (\(p.loops) boucle\(p.loops > 1 ? "s" : "")) : mesuré \(p.measured) ; seuil \(threshold)")
        }
        lines.append("")
        lines.append("## Heures habituelles des repas (décalage usualStartOffset appliqué)")
        if usualTimes.isEmpty { lines.append("Aucune habitude calculée (entrées des boucles absentes).") }
        for (i, u) in usualTimes.enumerated() {
            // Moins de 15 repas par type de jour : semaine et week-end partagent la même habitude, écrite une fois.
            let twin = usualTimes.indices.contains(where: { $0 != i && usualTimes[$0].moment == u.moment
                && usualTimes[$0].time == u.time && usualTimes[$0].knownMeals == u.knownMeals })
            if twin, usualTimes[..<i].contains(where: { $0.moment == u.moment }) { continue }
            let kind = twin ? "tous les jours, historique commun" : u.dayKind
            lines.append("- \(u.moment) (\(kind)) : \(u.time), décalage \(n(u.offsetMinutes)) min, fenêtre \(u.window), "
                         + "\(u.knownMeals) repas connu\(u.knownMeals > 1 ? "s" : "")\(u.insufficientHistory ? " (moins de 30)" : ""), glucides bas \(n(u.lowCarbs)) g, "
                         + "montée habituelle \(n(u.usualRise)) mg/dL")
        }
        lines.append("")
        lines.append("## Effet des corrections des 7 derniers jours sur le rejeu")
        if replayEffects.isEmpty { lines.append("Aucune correction proposée.") }
        for e in replayEffects {
            lines.append("- \(e.date) : \(e.changes) (\(e.accepted ? "adoptée" : (e.queued == true ? "en liste d'attente" : "refusée"))) : \(e.effect)")
        }
        return lines
    }
}
