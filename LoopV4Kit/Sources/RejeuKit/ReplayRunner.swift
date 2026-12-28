// RejeuKit : déroulé d'un rejeu, avec ou sans suivi de l'historique, et glycémie simulée d'une variante.
import Foundation
import LoopV4Kit

public struct ReplayRunResult: Sendable {
    public var doses: [ReplayDose]
    public var steps: [ReplayStep]
    public var episodes: [AutoMealEpisode]
    public var loops: Int
}

public enum ReplayRunner {
    /// Rejeu simple : chaque boucle reçoit l'entrée telle qu'elle a été enregistrée. Sert au contrôle de fidélité.
    public static func run(_ inputs: [GhostInput], config: ReplayConfig) -> ReplayRunResult {
        let center = ReplayCenter(config: config)
        for x in inputs.sorted(by: { $0.date < $1.date }) { center.step(x) }
        return ReplayRunResult(doses: center.doses, steps: center.steps, episodes: center.episodes, loops: inputs.count)
    }

    /// Rejeu dont l'historique suit les doses rejouées (mission de mesure, § 3) : les bolus automatiques rejoués
    /// remplacent les vrais dans les bolus injectés ; avec une `baseline`, la différence de dose entre la variante et
    /// la base modifie aussi l'insuline active, les glycémies et les prévisions des boucles suivantes.
    /// - Parameter baseline: doses du rejeu de base (règles de l'application, même suivi) ; nil : ce rejeu EST la base.
    public static func runFollowingHistory(_ inputs: [GhostInput], config: ReplayConfig,
                                           baseline: [ReplayDose]?) -> ReplayRunResult {
        let center = ReplayCenter(config: config)
        var own: [ReplayDose] = []
        for x in inputs.sorted(by: { $0.date < $1.date }) {
            var input = x
            // Seules les doses déjà parties comptent : la base et une variante identique voient ainsi exactement le
            // même historique à chaque boucle (zéro dose changée pour une variante sans effet).
            let replaced = (baseline ?? own).filter { $0.date < x.date }
            input.injectedBoluses = ReplayHistory.injected(real: x.injectedBoluses, replaced: replaced, own: own,
                                                           now: x.date)
            if let baseline { ReplayHistory.shift(&input, own: own, baseline: baseline) }
            if let dose = center.step(input).dose { own.append(dose) }
        }
        return ReplayRunResult(doses: center.doses, steps: center.steps, episodes: center.episodes, loops: inputs.count)
    }
}

/// Mesure d'une piste : son rejeu, comparé au rejeu de base, et la glycémie simulée qui en découle.
public struct TrackMeasure: Sendable {
    public var variant: ReplayVariant
    public var result: ReplayRunResult
    public var simulated: SimulatedGlucose
}

extension ReplayRunner {
    /// Rejeu de base (règles de l'application, historique qui suit ses propres doses) puis une mesure par piste.
    /// Une piste est comparée à la BASE, pas aux doses réelles : une variante sans effet rend ainsi exactement zéro
    /// dose changée, et l'écart de fidélité du rejeu ne se mêle pas à l'effet de la piste.
    public static func measure(_ inputs: [GhostInput], config: ReplayConfig,
                               variants: [ReplayVariant]) -> (base: ReplayRunResult, tracks: [TrackMeasure]) {
        let sorted = inputs.sorted { $0.date < $1.date }
        var reference = config
        reference.variant = .reference
        let base = runFollowingHistory(sorted, config: reference, baseline: nil)
        let tracks = variants.map { variant -> TrackMeasure in
            var c = config
            c.variant = variant
            let result = runFollowingHistory(sorted, config: c, baseline: base.doses)
            let extra = SimulatedGlucose.extra(inputs: sorted, baseline: base.doses, variant: result.doses)
            return TrackMeasure(variant: variant, result: result, simulated: SimulatedGlucose.evaluate(inputs: sorted, extra: extra))
        }
        return (base, tracks)
    }
}

/// Historique d'une boucle quand les doses rejouées remplacent les doses réelles.
public enum ReplayHistory {
    static let dateTolerance: TimeInterval = 150
    static let unitsTolerance = 0.051

    /// Bolus injectés vus par la boucle : les bolus de l'utilisateur, les envois automatiques réels que la base ne
    /// reproduit pas (restes de repas décidés par l'utilisateur, par exemple), et les doses du rejeu des 3 dernières
    /// heures. nil (journal illisible à cette boucle) reste nil.
    public static func injected(real: [InjectedBolus]?, replaced: [ReplayDose], own: [ReplayDose], now: Date) -> [InjectedBolus]? {
        guard let real else { return nil }
        var free = replaced
        var kept: [InjectedBolus] = []
        for bolus in real {
            if bolus.automatic, let index = free.firstIndex(where: {
                abs($0.date.timeIntervalSince(bolus.date)) <= dateTolerance && abs($0.units - bolus.units) <= unitsTolerance
            }) {
                free.remove(at: index)
            } else {
                kept.append(bolus)
            }
        }
        let from = now.addingTimeInterval(-BolusCeiling.window)
        kept += own.filter { $0.date >= from && $0.date <= now }.map { InjectedBolus(date: $0.date, units: $0.units, automatic: true) }
        return kept.sorted { $0.date < $1.date }
    }

    /// Différences de dose encore actives à `now` (variante moins base) : les doses identiques des deux rejeux
    /// s'annulent exactement, une différence plus vieille que la durée d'action de l'insuline est abandonnée
    /// (comme `DailyDebrief.replay` : au-delà, la trajectoire est inconnue).
    static func differences(own: [ReplayDose], baseline: [ReplayDose], input: GhostInput) -> [(date: Date, units: Double)] {
        let now = input.date
        var base = baseline.filter { $0.date < now }
        var signed: [(date: Date, units: Double)] = []
        for dose in own where dose.date < now {
            if let index = base.firstIndex(where: { $0.date == dose.date && $0.units == dose.units }) {
                base.remove(at: index)
            } else {
                signed.append((dose.date, dose.units))
            }
        }
        signed += base.map { ($0.date, -$0.units) }
        return signed.filter { now.timeIntervalSince($0.date) / 60 < input.curves.curve(at: $0.date).totalMinutes }
    }

    /// Applique à l'entrée l'effet des différences de dose : insuline active restante, glycémies passées et
    /// prévisions abaissées de (insuline en plus × part d'effet produite × sensibilité de la boucle observée), et
    /// correction demandée par Loop diminuée de l'insuline en plus (jamais sous zéro).
    /// Estimation prudente, jamais une prédiction : ni glucides ni réaction de la boucle.
    public static func shift(_ input: inout GhostInput, own: [ReplayDose], baseline: [ReplayDose]) {
        let active = differences(own: own, baseline: baseline, input: input)
        let sensitivity = input.therapy.sensitivity
        guard !active.isEmpty, sensitivity.isFinite, sensitivity > 0 else { return }
        let now = input.date
        let curves = input.curves
        func effect(at date: Date) -> Double {
            active.reduce(0) { sum, dose in
                sum + dose.units * curves.curve(at: dose.date).cumulativeEffect(minutes: date.timeIntervalSince(dose.date) / 60)
            }
        }
        func lowered(_ points: [GlucosePoint]) -> [GlucosePoint] {
            points.map { GlucosePoint(date: $0.date, mgdl: $0.mgdl - effect(at: $0.date) * sensitivity) }
        }
        input.insulinOnBoard += active.reduce(0) { sum, dose in
            sum + dose.units * (1 - curves.curve(at: dose.date).cumulativeEffect(minutes: now.timeIntervalSince(dose.date) / 60))
        }
        input.glucose = lowered(input.glucose)
        input.predicted = lowered(input.predicted)
        input.predictedInsulinOnly = lowered(input.predictedInsulinOnly)
        input.customPredicted = input.customPredicted.map(lowered)
        input.customPredictedInsulinOnly = input.customPredictedInsulinOnly.map(lowered)
        // Loop vise la glycémie finale prévue, que l'insuline en plus abaisse de (unités × sensibilité), que son effet
        // soit déjà produit ou encore à venir : au premier ordre, sa correction baisse d'autant d'unités. Sans cela,
        // le moteur redemanderait à la boucle suivante une dose que la variante vient de donner. Quand la variante
        // a donné MOINS que la base, la correction monte d'autant : estimation haute, donc prudente pour la mesure
        // du risque, si Loop ne demandait déjà plus rien.
        if input.loopCorrectionUnits.isFinite {
            input.loopCorrectionUnits = max(0, input.loopCorrectionUnits - active.reduce(0) { $0 + $1.units })
        }
    }
}

/// Glycémie simulée d'une variante et refus automatiques (protocole de l'utilisateur).
///
/// Méthode imposée, celle de `DailyDebrief.replay` (`SettingsReplay.swift`) : glycémie simulée = glycémie réelle −
/// (insuline en plus, accumulée selon la courbe d'action de l'insuline) × sensibilité de la boucle observée. Une
/// différence qui a dépassé sa durée d'action est abandonnée et rend le rejeu non concluant. ESTIMATION prudente :
/// ni glucides, ni réaction de la boucle. Jamais une prédiction.
public struct SimulatedGlucose: Equatable, Sendable {
    public static let low = 70.0
    public static let high = 180.0

    public var loops = 0
    /// Boucles dont la dose change entre la base et la variante.
    public var changedLoops = 0
    /// Insuline en plus avec la variante (négatif : en moins), en U.
    public var extraUnits = 0.0
    /// Boucles avec une glycémie lisible.
    public var measuredLoops = 0
    public var actualTimeInRange: Double?
    public var simulatedTimeInRange: Double?
    /// Boucles où une différence de dose est encore active, et temps dans la cible sur ces seules boucles.
    public var coveredLoops = 0
    public var coveredActualTimeInRange: Double?
    public var coveredSimulatedTimeInRange: Double?
    public var minimumActual: Double?
    public var minimumSimulated: Double?
    /// Boucles où la glycémie simulée passe sous 70 en dessous de la réelle.
    public var hypoLoops = 0
    /// Dont : la réelle était à 70 ou plus (hypoglycémie créée) ; sinon aggravée.
    public var hypoCreatedLoops = 0
    /// Périodes distinctes (séparées de plus de 30 min) d'hypoglycémie simulée créée ou aggravée.
    public var hypoEpisodes = 0
    /// Dates des boucles d'hypoglycémie simulée créée ou aggravée (détail par jour : dossier de mesure seulement).
    public var hypoDates: [Date] = []
    /// Une différence a dépassé sa durée d'action : la trajectoire ultérieure est inconnue.
    public var expiredDifference = false

    public enum Refusal: String, Sendable, CaseIterable {
        case hypo = "hypoglycémie simulée créée ou aggravée"
        case noChange = "aucune dose changée"
        case inconclusive = "non concluant au-delà de la durée d'action de l'insuline"
        case timeInRange = "temps dans la cible en baisse"
    }

    /// Les refus automatiques qui s'appliquent (vide : aucun refus automatique).
    public var refusals: [Refusal] {
        var result: [Refusal] = []
        if hypoLoops > 0 { result.append(.hypo) }
        if changedLoops == 0 { result.append(.noChange) }
        if expiredDifference { result.append(.inconclusive) }
        if let actual = actualTimeInRange, let simulated = simulatedTimeInRange, simulated < actual - 1e-9 {
            result.append(.timeInRange)
        }
        return result
    }

    /// - Parameter extra: insuline en plus à chaque boucle (variante moins base), même ordre que `inputs`.
    public static func evaluate(inputs: [GhostInput], extra: [Double]) -> SimulatedGlucose {
        precondition(inputs.count == extra.count)
        var result = SimulatedGlucose()
        result.loops = inputs.count
        result.changedLoops = extra.filter { abs($0) > 1e-9 }.count
        result.extraUnits = extra.reduce(0, +)
        var actual: [Double] = [], simulated: [Double] = []
        var coveredActual: [Double] = [], coveredSimulated: [Double] = []
        var active: [Int] = []
        var lastHypo: Date?
        for (i, input) in inputs.enumerated() {
            if abs(extra[i]) > 1e-9 { active.append(i) }
            active.removeAll { k in
                let source = inputs[k]
                let expired = input.date.timeIntervalSince(source.date) / 60 >= source.curves.curve(at: source.date).totalMinutes
                if expired { result.expiredDifference = true }
                return expired
            }
            guard let g = input.glucose.filter({ $0.date <= input.date && $0.mgdl.isFinite })
                .max(by: { $0.date < $1.date })?.mgdl else { continue }
            let sensitivity = input.therapy.sensitivity
            guard sensitivity.isFinite, sensitivity > 0 else { continue }
            var effect = 0.0
            for k in active {
                effect += extra[k] * inputs[k].curves.curve(at: inputs[k].date).cumulativeEffect(
                    minutes: input.date.timeIntervalSince(inputs[k].date) / 60)
            }
            let s = g - effect * sensitivity
            actual.append(g)
            simulated.append(s)
            if !active.isEmpty { coveredActual.append(g); coveredSimulated.append(s) }
            if s < low, s < g - 1e-9 {
                result.hypoLoops += 1
                result.hypoDates.append(input.date)
                if g >= low { result.hypoCreatedLoops += 1 }
                if lastHypo.map({ input.date.timeIntervalSince($0) > 30 * 60 }) ?? true { result.hypoEpisodes += 1 }
                lastHypo = input.date
            }
        }
        func tir(_ values: [Double]) -> Double? {
            values.isEmpty ? nil : Double(values.filter { $0 >= low && $0 <= high }.count) / Double(values.count)
        }
        result.measuredLoops = actual.count
        result.actualTimeInRange = tir(actual)
        result.simulatedTimeInRange = tir(simulated)
        result.coveredLoops = coveredActual.count
        result.coveredActualTimeInRange = tir(coveredActual)
        result.coveredSimulatedTimeInRange = tir(coveredSimulated)
        result.minimumActual = actual.min()
        result.minimumSimulated = simulated.min()
        return result
    }

    /// Insuline en plus par boucle : doses de la variante moins doses de la base, rangées à la boucle de leur envoi.
    public static func extra(inputs: [GhostInput], baseline: [ReplayDose], variant: [ReplayDose]) -> [Double] {
        var byDate: [Date: Double] = [:]
        for dose in variant { byDate[dose.date, default: 0] += dose.units }
        for dose in baseline { byDate[dose.date, default: 0] -= dose.units }
        return inputs.map { byDate[$0.date] ?? 0 }
    }
}
