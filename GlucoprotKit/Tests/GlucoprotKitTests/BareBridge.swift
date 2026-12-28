import XCTest
@testable import GlucoprotKit

/// Pont minimal : seul ce que le protocole exige ; `careReportLoopData` vient de la valeur par défaut.
@MainActor
final class BareBridge: GlucoprotLoopBridge {
    func addCarbs(_ carbs: Double, date: Date, foodType: String) async -> (saved: Bool, carbEntryID: UUID?) { (false, nil) }
    func changeMeal(_ moment: PreBolusHabit.Moment, on day: Date, to change: MealChangeRequest) {}
    func deleteCarbs(syncID: String) async -> LoopEditResult { .failed }
    func deleteManualDose(syncID: String) async -> LoopEditResult { .failed }
    func expectedMeals(now: Date) -> [ExpectedMealInfo] { [] }
    func glucoseSamples(since: Date) async -> [(date: Date, mgdl: Double)] { [] }
    func insulinDeliveries(start: Date, end: Date) async -> [InsulinDelivery] { [] }
    func insulinOnBoard() async -> Double? { nil }
    func logBolus(units: Double, date: Date) async -> String? { nil }
    func logMealIfMissing(date: Date, carbs: Double, bolus: Double, foodType: String) async
        -> (saved: Bool, carbEntryID: UUID?, carbEntryFound: Bool, manualDoseID: String?) { (false, nil, false, nil) }
    func loopCarbEntries(since: Date) async -> [LoopCarbEntry] { [] }
    func pilotHistory(start: Date, end: Date) -> [PilotPeriod] { [] }
    func preBolusHabits(now: Date) -> [PreBolusHabit] { [] }
    func presentBolus(carbs: Double, bolus: Double, date: Date, foodType: String, detail: String?,
                      completion: @escaping @MainActor (Double?, UUID?) -> Void) {}
    func presentCorrectionBolus() {}
    func proposeMealBolus(units: Double, reason: String) {}
    func proposeHabitualReminder(units: Double, reason: String, mealTime: Date, basis: HabitualDoseBasis?) {}
    func proposeMealBolus(units: Double, reason: String, mealTime: Date?, basis: HabitualDoseBasis?) {}
    func startAutomaticMeal(units: Double, carbs: Double, moment: String, mealTime: Date, reason: String,
                            basis: HabitualDoseBasis?) {}
    func presentPumpPilotSettings() {}
    func presentTherapySettings() {}
    func replaceCarbs(syncID: String, carbs: Double, date: Date) async -> LoopEditResult { .failed }
    func replaceManualDose(syncID: String, units: Double, date: Date) async -> LoopEditResult { .failed }
    func setSensorFaulty(_ faulty: Bool) {}
    func setTempBasal(unitsPerHour: Double, duration: TimeInterval) async -> String? { nil }
    func therapy() -> LoopTherapy { LoopTherapy() }
    var customForecastFromLoop: [(date: Date, mgdl: Double)]? { nil }
    var fullBackup: (any LoopFullBackup)? { nil }
    var isClosedLoopEnabled: Bool { false }
    var isPumpConfigured: Bool { false }
    var liveActivityEnabled: Bool = false
    var modeAfterSensorFault: String { "" }
    var onTherapyChange: (() -> Void)? { get { nil } set {} }
    var pilotsRealPump: Bool { false }
    var predictionWithoutPump: Bool = false
    var pumpPilotAlgorithmID: String { "" }
    var pumpPilotSummary: String { "" }
    var pumpStatus: String { "" }
    var recordsDosesOnly: Bool { false }
    var sensorFaultySince: Date? { nil }
    var userGivesMealBoluses: Bool { false }

    // Second repas (V104) : l'essai répond à la place de Loop et de son écran Bolus.
    var enteredMealAnswer: String?
    var closeSecondMealBolus: (@MainActor (Double?, UUID?) -> Void)?
    var splitDose: String?
    var delivered: Double?
    var enteredMealClosedLoop: Bool { enteredMealAnswer != nil }
    func sendEnteredMeal(units: Double, carbs: Double, mealDate: Date, requestID: UUID, unitsIndicated: Bool,
                         completion: @escaping @MainActor (Bool, String) -> Void) { completion(false, enteredMealAnswer ?? "") }
    func presentSecondMealBolus(carbs: Double, bolus: Double, date: Date, foodType: String,
                                completion: @escaping @MainActor (Double?, UUID?) -> Void) { closeSecondMealBolus = completion }
    func mealCoveredBySplitBolus(carbs: Double, mealID: UUID) -> String? { splitDose }
    func enteredMealDelivered(requestID: UUID) -> Double? { delivered }
}
