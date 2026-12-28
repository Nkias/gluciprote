// RejeuKit : sorties du rejeu. Le RÉSUMÉ ne contient que des totaux : il peut être recopié dans un rapport. Le DÉTAIL
// contient des relevés datés : il ne sort jamais du dossier de mesure.
import Foundation
import LoopV4Kit

/// Écart entre le rejeu et la réalité.
public struct ReplayGap: Equatable, Sendable {
    public enum Side: String, Sendable {
        case missing = "vraie dose non retrouvée"
        case extra = "dose calculée en trop"
    }
    public var side: Side
    public var kind: ReplayDose.Kind
    public var date: Date
    public var units: Double
    /// Cause classée, sans date ni valeur (comptée dans le résumé).
    public var cause: String
    /// Précision datée ou chiffrée (fichier de mesure seulement).
    public var detail: String
}

public struct FidelityOutput: Sendable {
    public var corrections: Fidelity
    public var mealParts: Fidelity
    public var gaps: [ReplayGap]
    /// Totaux seulement.
    public var summary: String
    /// Relevés datés : dossier de mesure seulement.
    public var detail: String
}

public enum ReplayReport {
    static func number(_ value: Double, digits: Int = 2) -> String {
        String(format: "%.\(digits)f", value).replacingOccurrences(of: ".", with: ",")
    }

    static func percent(_ value: Double?) -> String {
        value.map { number($0 * 100, digits: 1) + " %" } ?? "inconnu"
    }

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "Europe/Paris")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }

    static func label(_ reason: ReplayReason) -> String {
        switch reason {
        case .notPiloted: return "pompe non pilotée par l'algorithme sur mesure"
        case .mealEpisodeActive: return "épisode de repas en cours"
        case .mealWaiting: return "épisode de repas en attente de la montée"
        case .mealStarted: return "épisode de repas démarré"
        case .mealRefused: return "départ de repas refusé"
        case .mealPartRefused: return "part de repas refusée"
        case .quiet: return "silence après un envoi ou un geste de l'utilisateur"
        case .noProposal: return "aucune proposition"
        case .suggest: return "simple suggestion"
        case .withheld: return "correction retenue"
        case .refusedLocks: return "refus d'un verrou"
        case .refusedCeiling: return "plafond de 25 U sur 3 h"
        case .refusedPreSend: return "refus à la relecture avant l'envoi"
        case .sent: return "dose envoyée"
        }
    }

    static func line(_ name: String, _ f: Fidelity) -> String {
        "\(name) : \(f.realCount) réelles (\(number(f.realUnits)) U), \(f.calculatedCount) calculées (\(number(f.calculatedUnits)) U), "
            + "\(f.found) retrouvées (\(number(f.foundPercent, digits: 1)) %), \(f.extra) en trop (\(number(f.extraPercent, digits: 1)) %)."
    }

    private static func nearest<T>(_ items: [T], to date: Date, within: TimeInterval, date of: (T) -> Date,
                                   where keep: (T) -> Bool = { _ in true }) -> T? {
        items.filter { abs(of($0).timeIntervalSince(date)) <= within && keep($0) }
            .min { abs(of($0).timeIntervalSince(date)) < abs(of($1).timeIntervalSince(date)) }
    }

    /// Classe chaque écart d'un genre de dose. Une dose manquante : dose différente au même moment, même dose à un
    /// autre moment, sinon la raison du rejeu à la boucle qui précède l'envoi réel. Une dose en trop : ce que
    /// l'application a noté à ce moment-là dans son journal des actions.
    public static func gaps(real: [RealDose], calculated: [ReplayDose], kind: ReplayDose.Kind, steps: [ReplayStep],
                            actions: [ActionLine]) -> [ReplayGap] {
        let own = calculated.filter { $0.kind == kind }
        let (_, missing, extra) = Fidelity.compare(real: real, calculated: own)
        var result: [ReplayGap] = []
        for r in missing {
            var cause = "aucune boucle enregistrée à ce moment"
            var detail = ""
            if let near = nearest(extra, to: r.date, within: Fidelity.dateTolerance, date: { $0.date }) {
                cause = "dose différente au même moment"
                detail = "dose calculée : \(number(near.units)) U"
            } else if let shifted = nearest(extra, to: r.date, within: 15 * 60, date: { $0.date },
                                            where: { abs($0.units - r.units) <= Fidelity.unitsTolerance }) {
                cause = "même dose à un autre moment (15 min au plus)"
                detail = "décalage : \(Int(shifted.date.timeIntervalSince(r.date))) s"
            } else if let step = steps.last(where: { $0.date <= r.date.addingTimeInterval(1) }),
                      r.date.timeIntervalSince(step.date) <= 5 * 60 {
                cause = "le rejeu n'envoie pas : " + (step.cause ?? label(step.reason))
                detail = [label(step.reason), step.detail ?? ""].filter { !$0.isEmpty }.joined(separator: " ; ")
            }
            result.append(ReplayGap(side: .missing, kind: kind, date: r.date, units: r.units, cause: cause, detail: detail))
        }
        for c in extra {
            var cause = "aucune action notée par l'application à ce moment"
            var detail = ""
            if let near = nearest(missing, to: c.date, within: Fidelity.dateTolerance, date: { $0.date }) {
                cause = "dose différente au même moment"
                detail = "dose réelle : \(number(near.units)) U"
            } else if let shifted = nearest(missing, to: c.date, within: 15 * 60, date: { $0.date },
                                            where: { abs($0.units - c.units) <= Fidelity.unitsTolerance }) {
                cause = "même dose à un autre moment (15 min au plus)"
                detail = "décalage : \(Int(shifted.date.timeIntervalSince(c.date))) s"
            } else {
                let around = actions.filter { abs($0.date.timeIntervalSince(c.date)) <= 5 * 60 }
                if !around.isEmpty {
                    cause = "l'application a noté : " + Set(around.map(\.kind)).sorted().joined(separator: ", ")
                    detail = around.map { "\(stamp($0.date)) \($0.kind) \($0.reason ?? "")" }.joined(separator: " | ")
                }
            }
            result.append(ReplayGap(side: .extra, kind: kind, date: c.date, units: c.units, cause: cause, detail: detail))
        }
        return result.sorted { $0.date < $1.date }
    }

    private static func counted(_ causes: [String]) -> [String] {
        Dictionary(grouping: causes, by: { $0 }).map { ($0.key, $0.value.count) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            .map { "  - \($0.1) × \($0.0)" }
    }

    /// Contrôle de fidélité : résumé (totaux) et détail (relevés datés).
    public static func fidelity(from: String, to: String, days: Int, inputs: [GhostInput], config: ReplayConfig,
                                result: ReplayRunResult, real: RealDoses, actions: [ActionLine],
                                lowPredictionLimit: Double) -> FidelityOutput {
        let corrections = Fidelity.compare(real: real.corrections, calculated: result.doses.filter { $0.kind == .correction }).0
        let parts = Fidelity.compare(real: real.mealParts, calculated: result.doses.filter { $0.kind == .mealPart }).0
        let gaps = self.gaps(real: real.corrections, calculated: result.doses, kind: .correction, steps: result.steps, actions: actions)
            + self.gaps(real: real.mealParts, calculated: result.doses, kind: .mealPart, steps: result.steps, actions: actions)
        let piloted = result.steps.filter(\.piloted).count
        let unreadable = inputs.filter { $0.injectedBoluses == nil }.count
        var s: [String] = []
        s.append("Rejeu fidèle du \(from) au \(to) : \(days) jours, \(inputs.count) boucles, dont \(piloted) pilotées par "
                 + "l'algorithme sur mesure et \(unreadable) sans bolus injectés lisibles.")
        s.append("Fidélité des corrections automatiques (au moins 95 % retrouvées et au plus 5 % en trop) : "
                 + (corrections.reached ? "ATTEINTE." : "NON ATTEINTE, le rejeu est « non exploitable »."))
        s.append(line("Corrections automatiques", corrections))
        s.append(line("Parts de repas automatiques (mesurées à part)", parts))
        s.append("Vraies doses écartées : \(real.correctionsWithoutBolus) corrections notées au journal des actions sans bolus "
                 + "au journal d'insuline. Lignes « corrigée d'après la pompe » ignorées : \(real.ignoredPumpCorrections).")
        s.append("Bolus automatiques du journal d'insuline sur la fenêtre : \(real.automaticBolusCount) "
                 + "(\(number(real.automaticBolusUnits)) U), restes de repas décidés par l'utilisateur compris.")
        s.append("Seuil du verrou V2 lu sur ce Mac : \(number(lowPredictionLimit, digits: 0)) mg/dL (celui de l'iPhone n'est pas dans les relevés).")
        let first = inputs.map(\.date).min() ?? .distantPast, last = inputs.map(\.date).max() ?? .distantFuture
        let adopted = config.settingsHistory.filter { $0.date > first && $0.date <= last }.count
        s.append("Réglages de l'algorithme : version \(config.settings.version) en fin de fenêtre, \(adopted) adoption sur la fenêtre "
                 + "(chaque boucle est rejouée avec les réglages en vigueur à sa date).")
        s.append("Épisodes de repas automatiques du rejeu : \(result.episodes.count) clos.")
        for (title, side, kind) in [("Corrections non retrouvées, par cause", ReplayGap.Side.missing, ReplayDose.Kind.correction),
                                    ("Corrections en trop, par cause", .extra, .correction),
                                    ("Parts de repas non retrouvées, par cause", .missing, .mealPart),
                                    ("Parts de repas en trop, par cause", .extra, .mealPart)] {
            let causes = gaps.filter { $0.side == side && $0.kind == kind }.map(\.cause)
            s.append("\(title) : \(causes.isEmpty ? "aucune." : "")")
            s += counted(causes)
        }
        s.append("Boucles pilotées, par issue du rejeu :")
        s += counted(result.steps.filter(\.piloted).map { label($0.reason) })

        var d: [String] = ["DÉTAIL DATÉ : relevés réels, ce fichier ne sort pas du dossier de mesure.", ""]
        d.append("Écarts :")
        for gap in gaps {
            d.append("\(stamp(gap.date)) \(gap.kind.rawValue) \(number(gap.units)) U : \(gap.side.rawValue) ; \(gap.cause)"
                     + (gap.detail.isEmpty ? "" : " ; " + gap.detail))
        }
        d.append("")
        d.append("Contexte de chaque écart (boucles rejouées et actions réelles, de 45 min avant à 10 min après) :")
        for gap in gaps {
            d.append("--- \(stamp(gap.date)) \(gap.kind.rawValue) \(number(gap.units)) U : \(gap.side.rawValue)")
            let from = gap.date.addingTimeInterval(-45 * 60), to = gap.date.addingTimeInterval(10 * 60)
            var lines: [(Date, String)] = []
            for step in result.steps where step.date >= from && step.date <= to {
                var text = "boucle : " + label(step.reason)
                if let cause = step.cause { text += " (" + cause + ")" }
                if let dose = step.dose { text += " ; \(dose.kind.rawValue) \(number(dose.units)) U" }
                text += " ; glycémie \(step.glucose.map { number($0, digits: 0) } ?? "inconnue") ; insuline active \(number(step.insulinOnBoard))"
                if let detail = step.detail, !detail.isEmpty { text += " ; " + detail }
                if let note = step.episodeNote { text += " ; " + note }
                if let note = step.engineNote { text += " ; " + note }
                lines.append((step.date, text))
            }
            for action in actions where action.date >= from && action.date <= to {
                lines.append((action.date, "ACTION RÉELLE : \(action.kind) \(action.units.map { number($0) + " U" } ?? "") "
                              + "\(action.path ?? "") \(action.reason ?? "")"))
            }
            for (date, text) in lines.sorted(by: { $0.0 < $1.0 }) { d.append("  \(stamp(date)) \(text)") }
        }
        d.append("")
        d.append("Par jour (corrections réelles, retrouvées, calculées en trop ; parts réelles, retrouvées, en trop) :")
        let allDays = Set(real.corrections.map { ReplayData.day($0.date) } + real.mealParts.map { ReplayData.day($0.date) }
                          + result.doses.map { ReplayData.day($0.date) }).sorted()
        for day in allDays {
            func count(_ side: ReplayGap.Side, _ kind: ReplayDose.Kind) -> Int {
                gaps.filter { $0.side == side && $0.kind == kind && ReplayData.day($0.date) == day }.count
            }
            let rc = real.corrections.filter { ReplayData.day($0.date) == day }.count
            let rp = real.mealParts.filter { ReplayData.day($0.date) == day }.count
            d.append("\(day) : \(rc), \(rc - count(.missing, .correction)), \(count(.extra, .correction)) ; "
                     + "\(rp), \(rp - count(.missing, .mealPart)), \(count(.extra, .mealPart))")
        }
        d.append("")
        d.append("Doses calculées :")
        for dose in result.doses { d.append("\(stamp(dose.date)) \(dose.kind.rawValue) \(number(dose.units)) U") }
        return FidelityOutput(corrections: corrections, mealParts: parts, gaps: gaps, summary: s.joined(separator: "\n") + "\n",
                              detail: d.joined(separator: "\n") + "\n")
    }

    /// Mesure des pistes : totaux seulement. `reliable` faux : la fidélité n'est pas atteinte, rien n'est fiable.
    public static func tracks(base: ReplayRunResult, tracks: [TrackMeasure], reliable: Bool) -> String {
        func total(_ doses: [ReplayDose], _ kind: ReplayDose.Kind) -> String {
            let d = doses.filter { $0.kind == kind }
            return "\(d.count) (\(number(d.reduce(0) { $0 + $1.units })) U)"
        }
        var s: [String] = []
        s.append(reliable
                 ? "Mesure des pistes (fidélité atteinte) : estimation prudente, jamais une prédiction."
                 : "Mesure des pistes : la fidélité n'est PAS atteinte, AUCUN chiffre ci-dessous n'est fiable.")
        s.append("Rejeu de base (règles de l'application, historique qui suit ses propres doses) : corrections "
                 + "\(total(base.doses, .correction)), parts de repas \(total(base.doses, .mealPart)).")
        // Population que les pistes 2 et 3 peuvent toucher : les boucles où V4 retient tout.
        func underV4(_ steps: [ReplayStep]) -> [ReplayStep] {
            steps.filter { $0.piloted && !($0.insulinOnBoard <= SafetyLocks.highIOBLimit) }
        }
        let limit = number(SafetyLocks.highIOBLimit, digits: 0)
        s.append("Boucles pilotées avec plus de \(limit) U d'insuline active (verrou V4) dans le rejeu de base : "
                 + "\(underV4(base.steps).count) sur \(base.steps.filter(\.piloted).count) boucles pilotées.")
        // Issue d'une boucle sous V4, sans valeur : V4 seul (ce que les pistes 2 et 3 peuvent lever) ou avec d'autres verrous.
        func issue(_ step: ReplayStep) -> String {
            guard step.dose == nil, let cause = step.cause else { return label(step.reason) }
            let prefix = "verrous du moteur : "
            guard cause.hasPrefix(prefix) else { return label(step.reason) + " : " + cause }
            return label(step.reason) + (cause == prefix + SafetyLock.highIOB.rawValue ? " : verrou V4 seul" : " : verrou V4 et d'autres verrous")
        }
        for track in tracks {
            let g = track.simulated
            s.append("")
            s.append("\(track.variant.name) : corrections \(total(track.result.doses, .correction)), parts de repas "
                     + "\(total(track.result.doses, .mealPart)).")
            s.append("  Boucles dont la dose change : \(g.changedLoops) sur \(g.loops) ; insuline en plus : \(number(g.extraUnits)) U.")
            s.append("  Temps dans la cible (70 à 180) : réel \(percent(g.actualTimeInRange)), simulé \(percent(g.simulatedTimeInRange)) "
                     + "sur \(g.measuredLoops) boucles ; sur les \(g.coveredLoops) boucles où une dose changée agit encore : réel "
                     + "\(percent(g.coveredActualTimeInRange)), simulé \(percent(g.coveredSimulatedTimeInRange)).")
            s.append("  Hypoglycémies simulées créées ou aggravées : \(g.hypoLoops) boucles (dont \(g.hypoCreatedLoops) créées), en "
                     + "\(g.hypoEpisodes) périodes.")
            s.append("  Différence de dose sortie de sa durée d'action : \(g.expiredDifference ? "oui" : "non").")
            let locked = underV4(track.result.steps)
            if !locked.isEmpty {
                s.append("  Boucles pilotées avec plus de \(limit) U d'insuline active : \(locked.count), dont "
                         + "\(locked.filter(\.mealSignal).count) où le moteur propose un repas ou signale une montée ; par issue :")
                s += counted(locked.map(issue)).map { "  " + $0 }
            }
            let refusals = g.refusals
            s.append("  Refus automatiques : " + (refusals.isEmpty ? "aucun." : refusals.map(\.rawValue).joined(separator: " ; ") + "."))
        }
        return s.joined(separator: "\n") + "\n"
    }

    /// Détail daté des pistes : doses changées contre le rejeu de base, tableau par jour, glycémies les plus basses,
    /// puis boucles sous le verrou V4 où le moteur voit un repas. Relevés datés : dossier de mesure seulement.
    public static func trackDetail(base: ReplayRunResult, tracks: [TrackMeasure]) -> String {
        func described(_ dose: ReplayDose?) -> String {
            dose.map { "\($0.kind.rawValue) \(number($0.units)) U" } ?? "rien"
        }
        func total(_ doses: [ReplayDose]) -> String { "\(doses.count) (\(number(doses.reduce(0) { $0 + $1.units })) U)" }
        var d: [String] = ["", "PISTES : doses changées contre le rejeu de base, puis tableau par jour."]
        for track in tracks {
            d.append("")
            d.append("=== \(track.variant.name)")
            var left = base.doses
            var changed: [(date: Date, text: String)] = []
            for dose in track.result.doses {
                if let same = left.firstIndex(of: dose) {
                    left.remove(at: same)
                } else if let other = left.firstIndex(where: { $0.date == dose.date }) {
                    changed.append((dose.date, "\(described(left.remove(at: other))) dans la base ; \(described(dose)) avec la piste"))
                } else {
                    changed.append((dose.date, "rien dans la base ; \(described(dose)) avec la piste"))
                }
            }
            changed += left.map { ($0.date, "\(described($0)) dans la base ; rien avec la piste") }
            defer {
                // Population des pistes 2 et 3 : ce que le rejeu a fait là où le moteur voyait un repas sous V4.
                let signals = track.result.steps.filter {
                    $0.piloted && !($0.insulinOnBoard <= SafetyLocks.highIOBLimit) && $0.mealSignal
                }
                if !signals.isEmpty {
                    d.append("Boucles sous le verrou V4 où le moteur propose un repas ou signale une montée :")
                    for step in signals {
                        var text = label(step.reason)
                        if let cause = step.cause { text += " : " + cause }
                        for more in [step.detail, step.engineNote] {
                            if let more, !more.isEmpty { text += " ; " + more }
                        }
                        d.append("  \(stamp(step.date)) \(text)")
                    }
                }
            }
            if changed.isEmpty {
                d.append("Aucune dose changée.")
                continue
            }
            d.append("Doses changées :")
            for line in changed.sorted(by: { $0.date < $1.date }) { d.append("  \(stamp(line.date)) \(line.text)") }
            let hypo = track.simulated.hypoDates
            d.append("Par jour (doses de la base, doses de la piste, insuline en plus, boucles d'hypoglycémie simulée créée ou aggravée) :")
            let days = Set((base.doses + track.result.doses).map { ReplayData.day($0.date) } + hypo.map { ReplayData.day($0) }).sorted()
            for day in days {
                let b = base.doses.filter { ReplayData.day($0.date) == day }
                let v = track.result.doses.filter { ReplayData.day($0.date) == day }
                let extra = v.reduce(0) { $0 + $1.units } - b.reduce(0) { $0 + $1.units }
                d.append("  \(day) : \(total(b)), \(total(v)), \(extra < 0 ? "−" : "+")\(number(abs(extra))) U, "
                         + "\(hypo.filter { ReplayData.day($0) == day }.count)")
            }
            d.append("Glycémie la plus basse sur la fenêtre : réelle "
                     + "\(track.simulated.minimumActual.map { number($0, digits: 0) } ?? "inconnue") mg/dL, simulée "
                     + "\(track.simulated.minimumSimulated.map { number($0, digits: 0) } ?? "inconnue") mg/dL.")
        }
        return d.joined(separator: "\n") + "\n"
    }
}
