import Foundation
import LoopV4Kit

// Diagnostic local (sortie terminal seulement, jamais dans Git) : pour chaque repas saisi de ≥ 20 g, pic du CUSUM et
// du taux de glucides estimé dans les 2 h, et détections.
let args = CommandLine.arguments
let dataset = try JSONDecoder().decode(ReplayDataset.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
var s = KalmanCusumSettings()
for a in args.dropFirst(2) {
    let kv = a.split(separator: "=").map(String.init)
    guard kv.count == 2, let v = Double(kv[1]) else { continue }
    switch kv[0] {
    case "m": s.shift = v
    case "R": s.sensorVariance = v
    case "q": s.mealNoise = v
    case "tau": s.tauCarbs = v
    case "hd": s.carbRateThreshold = v
    case "gamma": s.falseAlarmInterval = v
    case "drift": s.driftNoise = v
    case "gn": s.glucoseNoise = v
    case "min": s.minCarbs = v
    default: break
    }
}
let days = dataset.days
let start = days[days.count - 14], end = days.last!.addingTimeInterval(86400)
var trace: [(Date, Double, Double, Double, Double)] = []
let found = MealDetectorBench.replay(dataset, variant: .cusum("d", "d", s), start: start, end: end) { t, d in
    let k = d as! KalmanCusumDetector
    trace.append((t, k.cusum, k.lastThreshold, k.carbRate, k.innovation))
}
let truth = MealDetectorBench.truth(dataset.meals).filter { $0.date >= start && $0.date < end && $0.carbs >= 20 }
let fmt = DateFormatter(); fmt.dateFormat = "dd/MM HH:mm"; fmt.timeZone = dataset.zone
for meal in truth {
    let w = trace.filter { $0.0 >= meal.date && $0.0 <= meal.date.addingTimeInterval(7200) }
    let gmax = w.map(\.1).max() ?? 0, ud = w.map(\.3).max() ?? 0, emax = w.map(\.4).max() ?? 0
    let bolus = dataset.insulin.filter { $0.units > 0 && abs($0.date.timeIntervalSince(meal.date)) < 3600 }.reduce(0) { $0 + $1.units }
    let det = found.first { $0.detectedAt >= meal.date.addingTimeInterval(-900) && $0.detectedAt <= meal.date.addingTimeInterval(7200) }
    print("\(fmt.string(from: meal.date)) \(Int(meal.carbs)) g bolus \(String(format: "%.1f", bolus)) | gmax \(String(format: "%.1f", gmax)) seuil \(String(format: "%.1f", w.first?.2 ?? 0)) ud1max \(String(format: "%.2f", ud)) emax \(String(format: "%.0f", emax)) | \(det.map { "DÉTECTÉ \(Int($0.carbs ?? 0)) g" } ?? "-")")
}
print("fausses :", found.filter { d in !truth.contains { d.detectedAt >= $0.date.addingTimeInterval(-900) && d.detectedAt <= $0.date.addingTimeInterval(7200) } }.count, "détections :", found.count)
