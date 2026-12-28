import Foundation
@testable import LoopV4Kit
@testable import RejeuKit

/// Données fictives des tests du rejeu, fabriquées ici : aucun relevé réel.
enum ReplayFixtures {
    static let paris = TimeZone(identifier: "Europe/Paris")!

    static func at(_ hour: Int, _ minute: Int = 0, day: Int = 15) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = paris
        return cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    /// Entrée fictive d'un algorithme sur mesure aux commandes ; glycémie fraîche (dernière mesure `ageSeconds`).
    static func input(_ now: Date, glucose: Double = 250, predicted30: Double = 260, predicted60: Double = 240,
                      iob: Double = 1, correction: Double = 3, ageSeconds: Double = 60,
                      injected: [InjectedBolus]? = [], meals: [MealRecord] = [], pilot: Bool = true,
                      trend: Double = 0, sensitivity: Double = 50) -> GhostInput {
        let past = stride(from: 0, through: 180, by: 5).map {
            GlucosePoint(date: now.addingTimeInterval(-ageSeconds - Double($0) * 60),
                         mgdl: glucose - trend * Double($0) / 5)
        }.sorted { $0.date < $1.date }
        let future = stride(from: 5, through: 360, by: 5).map { m -> GlucosePoint in
            let v = m == 30 ? predicted30 : (m == 60 ? predicted60 : 200)
            return GlucosePoint(date: now.addingTimeInterval(Double(m) * 60), mgdl: v)
        }
        var x = GhostInput(
            date: now, timeZone: paris, glucose: past, predicted: future, insulinOnBoard: iob,
            loopCorrectionUnits: correction, sensorReliable: true, pumpReachable: true, reservoir: 100,
            bolusInProgress: false, activityActive: false, lastAlcohol: nil, meals: meals,
            therapy: TherapyValues(sensitivity: sensitivity, carbRatio: 10, target: 100, suspendThreshold: 70, maxBolus: 10),
            realBolusUnits: 0, predictedInsulinOnly: future,
            notes: pilot ? [ReplayCenter.customPilotNote] : nil)
        x.injectedBoluses = injected
        return x
    }

    /// Règles du moteur quand l'algorithme sur mesure pilote (`GhostConnector.runGhost`).
    static var liveRules: GhostRules {
        var rules = GhostRules.rules(for: .closed)
        rules.mealDoses = .proposed
        return rules
    }

    static func decision(_ x: GhostInput) -> GhostDecision {
        GhostEngine.decide(x, journal: GhostJournal.inMemory(keepingHours: 24), settings: .default, mode: .live,
                           rules: liveRules, dosesKnownToLoop: true)
    }

    /// Épisode de repas parti hors repas, une part déjà envoyée, montée vue : la part suivante est due.
    static func offMealEpisode(start: Date, estimate: Double = 6, sent: Double = 1, glucose: Double = 200) -> AutoMealEpisode {
        var episode = AutoMealEpisode(moment: .lunch, mealTime: start, start: start, estimatedUnits: estimate,
                                      baselineGlucose: glucose)
        episode.offMeal = true
        episode.sentUnits = sent
        episode.parts = 1
        episode.lastSend = start
        episode.lastSendGlucose = glucose
        episode.riseSeen = true
        return episode
    }
}
