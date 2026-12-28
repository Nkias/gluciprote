import Foundation
import LoopV4Kit

// Banc d'essai des détecteurs de repas : une seule commande pour tout le classement.
//   swift run -c release meal-detect-bench <jeu.json> <dossier de sortie> [--quick]
// Le dossier de sortie doit être hors Git (donnees-rejeu/) : il contient les détections datées.
// Déterministe : même jeu, même résultat (aucun tirage aléatoire ; « graine » sans objet).

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("Usage : meal-detect-bench <jeu.json> <dossier de sortie> [--quick]")
    exit(1)
}
let quick = args.contains("--quick")
let outDir = URL(fileURLWithPath: args[2])
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let decoder = JSONDecoder()
let dataset = try decoder.decode(ReplayDataset.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
let days = dataset.days
let started = Date()
func log(_ text: String) {
    print(String(format: "[%5.0f s] ", Date().timeIntervalSince(started)) + text)
    fflush(stdout)
}
log("Jeu : \(days.count) jours entiers, \(dataset.meals.count) repas, \(dataset.insulin.count) doses")

func span(_ r: Range<Int>) -> (Date, Date) {
    (days[r.lowerBound], r.upperBound < days.count ? days[r.upperBound] : days[r.upperBound - 1].addingTimeInterval(86400))
}

let grid: (shifts: [Double], taus: [Double], rs: [Double], qs: [Double], gammas: [Double]) = quick
    ? ([0.75], [45], [20], [1e-7], [288])
    : ([0.5, 0.75, 1.0], [30, 45, 75], [10, 20, 40], [1e-8, 1e-7, 1e-6], [144, 288, 576])

/// Variantes de l'ablation, construites à partir des réglages de base calibrés.
func variants(base: KalmanCusumSettings, lambda: Double) -> [BenchVariant] {
    var habits = base; habits.habitsPrior = true; habits.habitsLambda = lambda
    var known = base; known.knownMeals = true
    var protein = known; protein.protein = true
    var adaptive = base; adaptive.adaptiveNoise = true
    var size = base; size.sizeCorrection = true
    return [
        .reference(),
        .cusum("cusum-base", "CUSUM base", base),
        .cusum("cusum-habits", "CUSUM + habitudes", habits),
        .cusum("cusum-known", "CUSUM + repas connus", known),
        .cusum("cusum-protein", "CUSUM + repas connus + protéines", protein),
        .cusum("cusum-adaptive", "CUSUM + bruit adaptatif", adaptive),
        .cusum("cusum-size", "CUSUM + correction de taille", size)
    ]
}

/// λ de l'a priori d'habitudes, choisi sur les jours d'entraînement.
func calibrateLambda(base: KalmanCusumSettings, start: Date, end: Date) -> Double {
    var best = (0.5, -Double.infinity)
    for lambda in quick ? [0.5] : [0.3, 0.5, 0.7] {
        var s = base; s.habitsPrior = true; s.habitsLambda = lambda
        let v = BenchVariant.cusum("l", "l", s)
        let m = MealDetectorBench.evaluate(dataset, variant: v,
                                           detections: MealDetectorBench.replay(dataset, variant: v, start: start, end: end),
                                           start: start, end: end)
        if m.score > best.1 { best = (lambda, m.score) }
    }
    return best.0
}

// 1. Validation par blocs : calibrage sur le passé, test sur les 7 jours suivants.
let folds = MealDetectorBench.folds(days: days)
guard let firstTest = folds.first?.test.lowerBound else {
    print("Historique trop court : au moins 28 jours entiers sont nécessaires.")
    exit(1)
}
var testDetections: [String: [MealDetection]] = [:]
var labels: [String: BenchVariant] = [:]
var foldNotes: [String] = []
for (i, fold) in folds.enumerated() {
    let (trainStart, trainEnd) = span(fold.train)
    let (testStart, testEnd) = span(fold.test)
    log("Bloc \(i + 1)/\(folds.count) : entraînement \(fold.train.count) j, test \(fold.test.count) j")
    let cal = MealDetectorBench.calibrate(dataset, start: trainStart, end: trainEnd, shifts: grid.shifts,
                                          tauCarbs: grid.taus, sensorVariances: grid.rs, mealNoises: grid.qs,
                                          intervals: grid.gammas) { log("  " + $0) }
    let lambda = calibrateLambda(base: cal.settings, start: trainStart, end: trainEnd)
    foldNotes.append("bloc \(i + 1) : m \(cal.settings.shift), τd \(cal.settings.tauCarbs), R \(cal.settings.sensorVariance), "
        + "q \(cal.settings.mealNoise), γ \(cal.settings.falseAlarmInterval), h_d \(String(format: "%.3f", cal.settings.carbRateThreshold)), λ \(lambda)")
    for v in variants(base: cal.settings, lambda: lambda) {
        labels[v.id] = v
        testDetections[v.id, default: []] += MealDetectorBench.replay(dataset, variant: v, start: testStart, end: testEnd)
    }
}
let (testStart, _) = span(firstTest..<firstTest + 1)
let testEnd = span(folds.last!.test).1
let ranking = labels.values.map { v in
    MealDetectorBench.evaluate(dataset, variant: v, detections: testDetections[v.id] ?? [], start: testStart, end: testEnd)
}.sorted { $0.score > $1.score }

// 2. Calibrage final sur tout l'historique (pour l'observation ; jamais appliqué au pilotage sans validation).
log("Calibrage final sur \(days.count) jours")
let (allStart, allEnd) = span(0..<days.count)
let final = MealDetectorBench.calibrate(dataset, start: allStart, end: allEnd, shifts: grid.shifts, tauCarbs: grid.taus,
                                        sensorVariances: grid.rs, mealNoises: grid.qs, intervals: grid.gammas) { log("  " + $0) }
let finalLambda = calibrateLambda(base: final.settings, start: allStart, end: allEnd)
var finalSettings = final.settings
finalSettings.habitsLambda = finalLambda
// V106 : le fichier calibré emporte la comparaison des jours d'essai, que l'écran affiche avant la validation.
let settingsFile = MealDetectorSettings(version: 2, base: finalSettings, validated: false, calibratedAt: Date(),
                                        comparison: MealDetectorComparison(ranking: ranking))
try settingsFile.save(to: outDir.appendingPathComponent("meal-detector-settings.json"))

// 3. Rapport : classement (agrégats seulement) et détections datées (hors Git).
func f(_ v: Double?, _ digits: Int = 0, _ suffix: String = "") -> String {
    v.map { String(format: "%.\(digits)f", $0) + suffix } ?? "—"
}
var md = "| Rang | Détecteur | Sensibilité | Délai médian (IQR) | Fausses alarmes / jour (jour / nuit) | Dont repas probables non saisis | Biais glucides (médian) | Erreur absolue | Erreur sur le début | TIR estimé* | Score |\n"
md += "|---|---|---|---|---|---|---|---|---|---|---|\n"
for (rank, m) in ranking.enumerated() {
    md += "| \(rank + 1) | \(m.label) | \(m.sensitivity.map { f($0 * 100, 0, " %") + " (\(m.detected)/\(m.truthMeals))" } ?? "sans objet") "
    md += "| \(f(m.delayMedian, 0, " min")) (\(f(m.delayQ1)) – \(f(m.delayQ3))) | \(f(m.falsePerDay, 2)) / \(f(m.falseNightPerDay, 2)) "
    md += "| \(m.probableUnentered) | \(f(m.carbBias, 0, " g")) | \(f(m.carbMAE, 0, " g")) | \(f(m.onsetErrorMedian, 0, " min")) "
    md += "| \(f(m.counterfactualTIR.map { $0 * 100 }, 0, " %")) | \(f(m.score, 3)) |\n"
}
let realTIR: Double = {
    let truth = MealDetectorBench.truth(dataset.meals).filter { $0.date >= testStart && $0.date < testEnd && $0.carbs >= 20 }
    var inRange = 0, total = 0
    for meal in truth {
        for p in dataset.glucose where p.date >= meal.date && p.date <= meal.date.addingTimeInterval(4 * 3600) {
            total += 1; if p.mgdl >= 70 && p.mgdl <= 180 { inRange += 1 }
        }
    }
    return total > 0 ? Double(inRange) / Double(total) : 0
}()
md += "\n\\* TIR estimé : ESTIMATION contrefactuelle (modèle d'insuline exponentiel de Loop, sensibilité constante), 4 h après chaque repas de ≥ 20 g, si la seule dose de repas avait été 80 % des glucides détectés. Pour comparaison, TIR réel mesuré sur les mêmes fenêtres (bolus de l'utilisateur) : \(f(realTIR * 100, 0, " %")).\n"
md += "\nJours de test : \(days.count - firstTest) (après au moins \(firstTest) jours d'entraînement), blocs : \(folds.count).\n\n"
md += foldNotes.map { "- " + $0 }.joined(separator: "\n") + "\n"
md += "\nRéglages finaux (tout l'historique, non validés) : m \(finalSettings.shift), τd \(finalSettings.tauCarbs), R \(finalSettings.sensorVariance), q \(finalSettings.mealNoise), γ \(finalSettings.falseAlarmInterval) (nuit \(finalSettings.nightFalseAlarmInterval)), h_d \(f(finalSettings.carbRateThreshold, 3)) g/min, λ \(finalLambda). Score d'entraînement \(f(final.trainingMetrics.score, 3)), \(final.tried) combinaisons essayées par calibrage.\n"
try md.write(to: outDir.appendingPathComponent("classement.md"), atomically: true, encoding: .utf8)

var csv = "detecteur,detecte_a,debut_estime,glucides,glucides_revises,confiance\n"
let iso = ISO8601DateFormatter()
for (id, list) in testDetections.sorted(by: { $0.key < $1.key }) {
    for d in list {
        csv += "\(id),\(iso.string(from: d.detectedAt)),\(iso.string(from: d.estimatedStart)),\(f(d.carbs)),\(f(d.revisedCarbs)),\(f(d.confidence, 2))\n"
    }
}
try csv.write(to: outDir.appendingPathComponent("detections.csv"), atomically: true, encoding: .utf8)
print(md)
log("Terminé. Fichiers : \(outDir.path)")
