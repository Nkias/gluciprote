import Foundation

// Détecteur de repas non annoncés Kalman + CUSUM (Mahmoudi et al., IFAC 2018 et BSPC 2019), mission du 05/12/2026.
// OBSERVATION SEULE par défaut : il détecte et estime, il n'envoie rien. Pas de 5 min.
//
// Modèle (minutes, mg/dL) : deux chaînes d'ordre 2, insuline → glycémie et glucides → glycémie, sous forme
// intégrante comme la prévision de Gluciprote (un bolus de D U fait baisser la glycémie de ISF × D au total ;
// C g de glucides la montent de CSF × C, CSF = ISF / ratio). L'article écrit K_I = τ_I · e · ISF pour une forme non
// intégrante : la forme intégrante garde le même effet total, choix noté dans le rapport.
//   état x = [G, I1, I2, D1, D2, ud1, ud2, d, P1, P2]
//   G'   = −ISF · I2 + CSF · D2 + CSF · P2 + d
//   I1'  = (u_I − I1) / τ_I        I2' = (I1 − I2) / τ_I              (u_I : insuline en U/min)
//   D1'  = (ud1 + u_C − D1) / τ_d  D2' = (D1 − D2) / τ_d              (u_C : glucides saisis connus, g/min)
//   ud1' = ud2,  ud2' = bruit blanc (taux d'ingestion inconnu, double intégrateur)
//   d'   = bruit blanc (dérive lente : foie, basale pas tout à fait juste)
//   P1'  = (u_P − P1) / τ_P        P2' = (P1 − P2) / τ_P              (protéines saisies, équivalent glucides lent)
// Mesure : y = G + bruit capteur (variance R).

/// Réglages du détecteur : valeurs bornées, version, valeurs par défaut sûres si le fichier est illisible.
public struct KalmanCusumSettings: Codable, Equatable, Sendable {
    public enum CusumForm: String, Codable, Sendable { case normalized, paper }

    // Modèle
    public var tauCarbs: Double = 45            // min, ajustée entre 30 et 300
    public var sensorVariance: Double = 20      // (mg/dL)², R (Libre via LibreLinkUp : données déjà lissées)
    public var mealNoise: Double = 1e-7         // variance de ud2 par min ((g/min²)² / min)
    public var driftNoise: Double = 1e-6        // variance de d par min
    public var glucoseNoise: Double = 0.05      // variance de G par min (erreur de modèle)
    // CUSUM (forme normalisée, minimax) : changement à détecter m (en écarts-types), intervalle moyen entre
    // fausses alarmes γ (échantillons de 5 min) le jour et la nuit.
    public var cusumForm: CusumForm = .normalized
    public var shift: Double = 0.75
    public var falseAlarmInterval: Double = 288
    public var nightFalseAlarmInterval: Double = 864
    // Forme de l'article : g = max(0, g + e − µ0 − β/2), alarme si g > h · σ² / β.
    public var paperBeta: Double = 10
    public var paperH: Double = 5
    // Test 2 et annonce
    public var carbRateThreshold: Double = 0.05 // h_d, g/min
    public var minCarbs: Double = 20            // g
    public var refractoryMinutes: Double = 120
    // Améliorations (interrupteurs, mesurées par ablation)
    public var habitsPrior = false
    public var habitsLambda: Double = 0.5
    public var habitsFloor: Double = 0.5        // jamais sous 50 % du seuil
    public var knownMeals = false
    public var protein = false
    public var proteinFactor: Double = 0.5      // g d'équivalent glucides par g de protéines
    public var adaptiveNoise = false
    public var sizeCorrection = false

    public init() {}

    static let bounds: [String: ClosedRange<Double>] = [
        "tauCarbs": 30...300, "sensorVariance": 10...400, "mealNoise": 1e-8...1e-2, "driftNoise": 1e-7...1e-2,
        "glucoseNoise": 0.01...10, "shift": 0.25...3, "falseAlarmInterval": 50...10_000,
        "nightFalseAlarmInterval": 50...20_000, "paperBeta": 1...50, "paperH": 0.5...50,
        "carbRateThreshold": 0...2, "minCarbs": 5...60, "refractoryMinutes": 60...240, "habitsLambda": 0...0.9,
        "habitsFloor": 0.2...1, "proteinFactor": 0...1
    ]

    /// Ramène chaque valeur dans ses bornes (NaN → défaut).
    public var bounded: KalmanCusumSettings {
        var s = self
        let d = KalmanCusumSettings()
        func b(_ name: String, _ v: Double, _ fallback: Double) -> Double {
            guard v.isFinite, let r = Self.bounds[name] else { return fallback }
            return min(max(v, r.lowerBound), r.upperBound)
        }
        s.tauCarbs = b("tauCarbs", tauCarbs, d.tauCarbs)
        s.sensorVariance = b("sensorVariance", sensorVariance, d.sensorVariance)
        s.mealNoise = b("mealNoise", mealNoise, d.mealNoise)
        s.driftNoise = b("driftNoise", driftNoise, d.driftNoise)
        s.glucoseNoise = b("glucoseNoise", glucoseNoise, d.glucoseNoise)
        s.shift = b("shift", shift, d.shift)
        s.falseAlarmInterval = b("falseAlarmInterval", falseAlarmInterval, d.falseAlarmInterval)
        s.nightFalseAlarmInterval = b("nightFalseAlarmInterval", nightFalseAlarmInterval, d.nightFalseAlarmInterval)
        s.paperBeta = b("paperBeta", paperBeta, d.paperBeta)
        s.paperH = b("paperH", paperH, d.paperH)
        s.carbRateThreshold = b("carbRateThreshold", carbRateThreshold, d.carbRateThreshold)
        s.minCarbs = b("minCarbs", minCarbs, d.minCarbs)
        s.refractoryMinutes = b("refractoryMinutes", refractoryMinutes, d.refractoryMinutes)
        s.habitsLambda = b("habitsLambda", habitsLambda, d.habitsLambda)
        s.habitsFloor = b("habitsFloor", habitsFloor, d.habitsFloor)
        s.proteinFactor = b("proteinFactor", proteinFactor, d.proteinFactor)
        return s
    }

    public init(from decoder: Decoder) throws {
        // Lecture tolérante : une clé absente ou illisible garde sa valeur par défaut.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = KalmanCusumSettings()
        func r(_ k: CodingKeys, _ v: Double) -> Double { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? v }
        func f(_ k: CodingKeys, _ v: Bool) -> Bool { (try? c.decodeIfPresent(Bool.self, forKey: k)) ?? v }
        tauCarbs = r(.tauCarbs, d.tauCarbs); sensorVariance = r(.sensorVariance, d.sensorVariance)
        mealNoise = r(.mealNoise, d.mealNoise); driftNoise = r(.driftNoise, d.driftNoise)
        glucoseNoise = r(.glucoseNoise, d.glucoseNoise)
        cusumForm = (try? c.decodeIfPresent(CusumForm.self, forKey: .cusumForm)) ?? d.cusumForm
        shift = r(.shift, d.shift); falseAlarmInterval = r(.falseAlarmInterval, d.falseAlarmInterval)
        nightFalseAlarmInterval = r(.nightFalseAlarmInterval, d.nightFalseAlarmInterval)
        paperBeta = r(.paperBeta, d.paperBeta); paperH = r(.paperH, d.paperH)
        carbRateThreshold = r(.carbRateThreshold, d.carbRateThreshold); minCarbs = r(.minCarbs, d.minCarbs)
        refractoryMinutes = r(.refractoryMinutes, d.refractoryMinutes)
        habitsPrior = f(.habitsPrior, false); habitsLambda = r(.habitsLambda, d.habitsLambda)
        habitsFloor = r(.habitsFloor, d.habitsFloor); knownMeals = f(.knownMeals, false); protein = f(.protein, false)
        proteinFactor = r(.proteinFactor, d.proteinFactor); adaptiveNoise = f(.adaptiveNoise, false)
        sizeCorrection = f(.sizeCorrection, false)
        self = self.bounded
    }

    /// Seuil τ du CUSUM normalisé pour un intervalle moyen entre fausses alarmes γ (approximation de Siegmund :
    /// ARL₀ ≈ (e^{h'} − h' − 1) / (m²/2), h' = τ + 1,166 m). Résolu par dichotomie.
    public static func threshold(falseAlarmInterval gamma: Double, shift m: Double) -> Double {
        func arl(_ tau: Double) -> Double {
            let h = tau + 1.166 * m
            return (exp(h) - h - 1) / (m * m / 2)
        }
        var lo = 0.0, hi = 60.0
        for _ in 0..<100 {
            let mid = (lo + hi) / 2
            if arl(mid) < gamma { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }
}

/// Réglages de tous les détecteurs CUSUM (fichier versionné) ; la version calibrée n'est jamais appliquée au
/// pilotage sans validation (`validated`).
public struct MealDetectorSettings: Codable, Equatable, Sendable {
    public var version: Int
    public var base: KalmanCusumSettings
    /// Calibré sur l'historique et validé en conception : seulement alors utilisable pour piloter.
    public var validated: Bool
    public var calibratedAt: Date?
    /// Comparaison avec la détection actuelle, mesurée par le banc qui a produit ces réglages (V106) ; nil pour un
    /// fichier plus ancien. Sert seulement à l'affichage : le moteur ne la lit pas.
    public var comparison: MealDetectorComparison?

    public init(version: Int = 1, base: KalmanCusumSettings = KalmanCusumSettings(), validated: Bool = false,
                calibratedAt: Date? = nil, comparison: MealDetectorComparison? = nil) {
        self.version = version
        self.base = base.bounded
        self.validated = validated
        self.calibratedAt = calibratedAt
        self.comparison = comparison
    }

    public static let `default` = MealDetectorSettings()

    /// Variante « + habitudes » : le même détecteur, avec l'a priori d'heure des repas.
    public var withHabits: KalmanCusumSettings {
        var s = base
        s.habitsPrior = true
        return s
    }

    public static var defaultURL: URL {
        GhostJournal.journalURL.deletingLastPathComponent().appendingPathComponent("meal-detector-settings.json")
    }

    /// Lecture sûre : fichier absent ou illisible → valeurs par défaut.
    public static func load(from url: URL = defaultURL) -> MealDetectorSettings {
        MealCalibrationRead.read(from: url).settings
    }

    public func save(to url: URL = defaultURL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

// MARK: - Modèle discrétisé

struct MealStateModel {
    static let n = 10
    static let step = 5.0          // min
    let ad: Matrix
    let bInsulin: [Double]         // réponse de l'état à 1 U/min pendant un pas
    let bCarbs: [Double]           // à 1 g/min de glucides connus
    let bProtein: [Double]
    let qd: Matrix

    /// - Parameters: isf en mg/dL/U, carbRatio en g/U, tauInsulin et tauCarbs en minutes.
    init(isf: Double, carbRatio: Double, tauInsulin: Double, settings s: KalmanCusumSettings) {
        let n = Self.n
        let csf = isf / carbRatio
        let tauP = 2.5 * s.tauCarbs
        var a = Matrix(rows: n, cols: n)
        a[0, 2] = -isf; a[0, 4] = csf; a[0, 9] = csf; a[0, 7] = 1
        a[1, 1] = -1 / tauInsulin
        a[2, 1] = 1 / tauInsulin; a[2, 2] = -1 / tauInsulin
        a[3, 3] = -1 / s.tauCarbs; a[3, 5] = 1 / s.tauCarbs
        a[4, 3] = 1 / s.tauCarbs; a[4, 4] = -1 / s.tauCarbs
        a[5, 6] = 1
        a[8, 8] = -1 / tauP
        a[9, 8] = 1 / tauP; a[9, 9] = -1 / tauP
        // Entrées : colonnes 0 (insuline → I1), 1 (glucides connus → D1), 2 (protéines → P1).
        var b = Matrix(rows: n, cols: 3)
        b[1, 0] = 1 / tauInsulin
        b[3, 1] = 1 / s.tauCarbs
        b[8, 2] = 1 / tauP
        // Discrétisation exacte (maintien d'ordre zéro) : exp([[A, B], [0, 0]] · T).
        var aug = Matrix(rows: n + 3, cols: n + 3)
        for i in 0..<n {
            for j in 0..<n { aug[i, j] = a[i, j] * Self.step }
            for j in 0..<3 { aug[i, n + j] = b[i, j] * Self.step }
        }
        let e = aug.exponential
        ad = e.block(0, 0, n, n)
        let bd = e.block(0, n, n, 3)
        bInsulin = (0..<n).map { bd[$0, 0] }
        bCarbs = (0..<n).map { bd[$0, 1] }
        bProtein = (0..<n).map { bd[$0, 2] }
        // Bruit de processus (Van Loan) : M = [[−A, Qc], [0, Aᵀ]] · T.
        // Bruit infime sur chaque état : la covariance des états jamais excités (protéines, insuline) ne s'effondre
        // pas, et la matrice reste inversible pour le lisseur.
        var qc = Matrix.identity(n) * 1e-9
        qc[0, 0] = s.glucoseNoise
        qc[6, 6] = s.mealNoise
        qc[7, 7] = s.driftNoise
        var m = Matrix(rows: 2 * n, cols: 2 * n)
        for i in 0..<n {
            for j in 0..<n {
                m[i, j] = -a[i, j] * Self.step
                m[i, n + j] = qc[i, j] * Self.step
                m[n + i, n + j] = a[j, i] * Self.step
            }
        }
        let f = m.exponential
        let g12 = f.block(0, n, n, n)
        qd = (ad * g12).symmetrized
    }
}

// MARK: - Détecteur

/// Détecteur Kalman + CUSUM. État complet sérialisable (filtre, CUSUM, mémoire du lisseur).
public final class KalmanCusumDetector: MealDetector {
    public let id: String
    public let label: String
    public private(set) var settings: KalmanCusumSettings

    struct Snapshot: Codable {
        var time: Date
        var xPred: [Double]
        var pPred: [Double]
        var xFilt: [Double]
        var pFilt: [Double]
    }

    struct Pending: Codable {
        var detection: MealDetection
        var startIndexTime: Date
        var reviseAt: Date
        var moment: MealMoment?
    }

    struct State: Codable {
        var time: Date?
        var x: [Double] = Array(repeating: 0, count: MealStateModel.n)
        var p: [Double] = []
        var gPlus = 0.0
        var gMinus = 0.0
        var paperG = 0.0
        var positiveRun = 0
        var lastAlarm: Date?
        var lastMeasurement: Date?
        var freezeUntil: Date?
        var sensorVariance: Double?
        var innovations: [Double] = []
        var predictedVariances: [Double] = []
        var history: [Snapshot] = []
        var pending: [Pending] = []
        var lastDoseTime: Date?
        /// Alarme dont la taille n'atteignait pas encore 20 g : début estimé et heure de l'alarme.
        var candidateStart: Date?
        var candidateSince: Date?
        // Diagnostic (affichage, banc d'essai)
        var lastInnovation = 0.0
        var lastThreshold = 0.0
    }

    var state = State()
    private var model: MealStateModel?
    private var modelKey: [Double] = []

    public init(id: String, label: String, settings: KalmanCusumSettings) {
        self.id = id
        self.label = label
        self.settings = settings.bounded
    }

    /// Taux de glucides estimé (g/min) et statistique CUSUM, pour le diagnostic et le calibrage.
    public var carbRate: Double { state.x[5] }
    public var cusum: Double { state.gPlus }
    public var lastThreshold: Double { state.lastThreshold }
    public var innovation: Double { state.lastInnovation }

    static let historyLength = 48            // 4 h de mémoire pour le lisseur
    static let candidateMinutes = 60.0       // taille réévaluée 60 min au plus après l'alarme
    static let maxOnsetSteps = 18            // début du repas cherché au plus 90 min avant l'alarme
    static let reinitGap = 30.0 * 60         // trou de mesure au-delà duquel le filtre repart de la mesure
    static let warmup = 60.0 * 60            // après un long trou (nouveau capteur) : CUSUM gelé 1 h
    static let longGap = 2.0 * 3600
    static let compressionSlope = -3.0       // mg/dL/min : chute brutale typique d'une compression

    public func step(_ input: MealDetectorInput) -> [MealDetection] {
        let s = settings
        let isf = input.therapy.sensitivity, ratio = input.therapy.carbRatio
        guard isf.isFinite, isf > 0, ratio.isFinite, ratio > 0 else { return [] }
        let tauI = max(20, min(120, input.insulinPeakMinutes))
        let key = [isf, ratio, tauI]
        if model == nil || key != modelKey {
            model = MealStateModel(isf: isf, carbRatio: ratio, tauInsulin: tauI, settings: s)
            modelKey = key
        }
        guard let model else { return [] }
        let stepSeconds = MealStateModel.step * 60
        // Grille de 5 min alignée sur l'horloge.
        let now = Date(timeIntervalSinceReferenceDate: floor(input.date.timeIntervalSinceReferenceDate / stepSeconds) * stepSeconds)
        let points = input.glucose.filter { $0.mgdl.isFinite && $0.mgdl > 0 && $0.date <= input.date }
            .sorted { $0.date < $1.date }
        var output: [MealDetection] = []
        guard let first = points.last(where: { $0.date <= now }) else { return [] }
        if state.time == nil || state.p.isEmpty {
            initialize(at: now, glucose: first.mgdl)
            state.lastDoseTime = now
            return []
        }
        var t = state.time!.addingTimeInterval(stepSeconds)
        // Rattrapage borné : au plus 24 h de pas.
        if now.timeIntervalSince(t) > 86400 { initialize(at: now, glucose: first.mgdl); return [] }
        while t <= now {
            output += advance(to: t, input: input, points: points, model: model)
            t = t.addingTimeInterval(stepSeconds)
        }
        return output
    }

    private func initialize(at time: Date, glucose: Double) {
        var x = Array(repeating: 0.0, count: MealStateModel.n)
        x[0] = glucose
        let p = Matrix.diagonal([settings.sensorVariance, 1e-4, 1e-4, 1e-3, 1e-3, 1e-2, 1e-5, 0.05, 1e-3, 1e-3])
        let keep = state
        state = State()
        state.time = time
        state.x = x
        state.p = p.values
        state.lastMeasurement = time
        state.lastAlarm = keep.lastAlarm
        state.pending = keep.pending
        state.lastDoseTime = keep.lastDoseTime
        state.freezeUntil = keep.freezeUntil
    }

    /// Mesure interpolée à `t` (points à moins de 10 min de part et d'autre), sinon la plus proche à moins de 5 min.
    static func measurement(at t: Date, in points: [GlucosePoint]) -> Double? {
        let before = points.last { $0.date <= t }
        let after = points.first { $0.date > t }
        if let b = before, t.timeIntervalSince(b.date) <= 300 {
            if let a = after, a.date.timeIntervalSince(b.date) <= 600, t.timeIntervalSince(b.date) > 0 {
                let f = t.timeIntervalSince(b.date) / a.date.timeIntervalSince(b.date)
                return b.mgdl + f * (a.mgdl - b.mgdl)
            }
            return b.mgdl
        }
        return nil
    }

    private func advance(to t: Date, input: MealDetectorInput, points: [GlucosePoint],
                         model: MealStateModel) -> [MealDetection] {
        let s = settings
        let n = MealStateModel.n
        let stepSeconds = MealStateModel.step * 60
        let y = Self.measurement(at: t, in: points)
        // Trou de mesure trop long : le filtre repart de la mesure (CUSUM conservé, gelé si nouveau capteur).
        if let y, let last = state.lastMeasurement, t.timeIntervalSince(last) > Self.reinitGap {
            let gap = t.timeIntervalSince(last)
            let (g, gm, run) = (state.gPlus, state.gMinus, state.positiveRun)
            initialize(at: t, glucose: y)
            state.gPlus = g; state.gMinus = gm; state.positiveRun = run
            if s.adaptiveNoise && gap > Self.longGap { state.freezeUntil = t.addingTimeInterval(Self.warmup) }
            return []
        }
        // Entrées du pas (maintien d'ordre zéro) : doses datées dans ]t − 5 min ; t].
        let from = max(t.addingTimeInterval(-stepSeconds), state.lastDoseTime ?? .distantPast)
        let units = input.insulin.filter { $0.date > from && $0.date <= t && $0.units.isFinite }
            .reduce(0) { $0 + $1.units }
        state.lastDoseTime = t
        var uCarbs = 0.0, uProtein = 0.0
        if s.knownMeals {
            // Glucides saisis : répartis sur 15 min à partir de l'heure du repas.
            for meal in input.meals where meal.carbs.isFinite && meal.carbs > 0 {
                let age = t.timeIntervalSince(meal.date)
                if age > 0 && age <= 15 * 60 { uCarbs += meal.carbs / 15 }
                if s.protein, meal.protein.isFinite, meal.protein > 0, age > 0, age <= 15 * 60 {
                    uProtein += meal.protein * s.proteinFactor / 15
                }
            }
        }
        // Prédiction
        let p = Matrix(rows: n, cols: n, values: state.p)
        var x = model.ad.multiply(state.x)
        let uI = units / MealStateModel.step
        for i in 0..<n { x[i] += model.bInsulin[i] * uI + model.bCarbs[i] * uCarbs + model.bProtein[i] * uProtein }
        let pPred = (model.ad * p * model.ad.transposed + model.qd).symmetrized
        state.time = t
        var snapshot = Snapshot(time: t, xPred: x, pPred: pPred.values, xFilt: x, pFilt: pPred.values)
        guard let y else {
            state.x = x
            state.p = pPred.values
            record(snapshot)
            return []
        }
        // Mise à jour
        var r = state.sensorVariance ?? s.sensorVariance
        let e = y - x[0]
        let sInnov = pPred[0, 0] + r
        var k = [Double](repeating: 0, count: n)
        for i in 0..<n { k[i] = pPred[i, 0] / sInnov }
        for i in 0..<n { x[i] += k[i] * e }
        var pNew = pPred
        for i in 0..<n { for j in 0..<n { pNew[i, j] -= k[i] * k[j] * sInnov } }
        pNew = pNew.symmetrized
        // Pas de projection du taux de glucides sur ≥ 0 (comme l'article) : une projection simple bloque le filtre
        // quand la glycémie baisse plus que prévu (insuline non notée). Le zéro n'est appliqué qu'à la taille.
        state.x = x
        state.p = pNew.values
        snapshot.xFilt = x
        snapshot.pFilt = pNew.values
        record(snapshot)
        let previous = state.lastMeasurement
        state.lastMeasurement = t
        // Bruit adaptatif : variance du capteur estimée sur les innovations (méthode de covariance des innovations).
        if s.adaptiveNoise {
            state.innovations.append(e)
            state.predictedVariances.append(pPred[0, 0])
            if state.innovations.count > 24 { state.innovations.removeFirst(); state.predictedVariances.removeFirst() }
            if state.innovations.count >= 12 {
                let meanSq = state.innovations.reduce(0) { $0 + $1 * $1 } / Double(state.innovations.count)
                let meanP = state.predictedVariances.reduce(0, +) / Double(state.predictedVariances.count)
                r = min(max(meanSq - meanP, s.sensorVariance / 4), s.sensorVariance * 4)
                state.sensorVariance = r
            }
            // Compression : chute brutale → CUSUM gelé 30 min (pas remis à zéro).
            if let previous, let lastValue = Self.measurement(at: previous, in: points) {
                let slope = (y - lastValue) / (t.timeIntervalSince(previous) / 60)
                if slope < Self.compressionSlope { state.freezeUntil = t.addingTimeInterval(30 * 60) }
            }
        }
        state.lastInnovation = e
        if let freeze = state.freezeUntil, t < freeze { return revise(at: t, input: input) }
        // CUSUM
        let sigma = sqrt(sInnov)
        let normalized = e / sigma
        let m = s.shift
        state.gPlus = max(0, state.gPlus + m * normalized - m * m / 2)
        state.gMinus = max(0, state.gMinus - m * normalized - m * m / 2)
        state.paperG = max(0, state.paperG + e - s.paperBeta / 2)
        state.positiveRun = (s.cusumForm == .paper ? state.paperG : state.gPlus) > 0 ? state.positiveRun + 1 : 0
        let night = Self.isNight(t, timeZone: input.timeZone)
        var tau = KalmanCusumSettings.threshold(falseAlarmInterval: night ? s.nightFalseAlarmInterval : s.falseAlarmInterval,
                                                shift: m)
        if s.habitsPrior {
            let p = Self.mealProbability(at: t, habits: input.cusumSchedule, timeZone: input.timeZone)
            tau *= max(s.habitsFloor, 1 - s.habitsLambda * p)
        }
        state.lastThreshold = tau
        let alarm: Bool
        switch s.cusumForm {
        case .normalized: alarm = state.gPlus > tau
        case .paper: alarm = state.paperG > s.paperH * sInnov / s.paperBeta
        }
        var output = revise(at: t, input: input)
        // Candidat en attente : la taille est réévaluée à chaque pas pendant 60 min au plus.
        if let start = state.candidateStart, let since = state.candidateSince {
            if t.timeIntervalSince(since) > Self.candidateMinutes * 60 {
                state.candidateStart = nil
                state.candidateSince = nil
            } else if let (carbs, _) = smoothedCarbs(from: start, to: t, model: model), carbs > s.minCarbs {
                state.candidateStart = nil
                state.candidateSince = nil
                resetCusum()
                output.append(announce(start: start, at: t, carbs: carbs, timeZone: input.timeZone))
                return output
            }
        }
        guard alarm, x[5] > s.carbRateThreshold else { return output }
        let run = state.positiveRun
        if let last = state.lastAlarm, t.timeIntervalSince(last) < s.refractoryMinutes * 60 {
            resetCusum()
            return output
        }
        // Début estimé k̂0 = k_a − N ; taille = intégrale du taux lissé (RTS) entre k̂0 et k_a, au-dessus du taux
        // d'avant le repas (le modèle n'est pas parfait : le taux de base n'est pas toujours nul).
        // N est borné à 90 min : un CUSUM « préchargé » par un écart lent du modèle ne fait pas remonter le début
        // du repas de plusieurs heures.
        let start = t.addingTimeInterval(-Double(min(run, Self.maxOnsetSteps)) * MealStateModel.step * 60)
        guard let (carbs, _) = smoothedCarbs(from: start, to: t, model: model) else { resetCusum(); return output }
        resetCusum()
        // Taille encore ≤ 20 g : candidat, réévalué aux pas suivants (le repas continue d'être absorbé).
        // Variante « repas connus » : seul l'écart au repas saisi compte, et lui aussi doit dépasser 20 g.
        guard carbs > s.minCarbs else {
            if state.candidateStart == nil {
                state.candidateStart = start
                state.candidateSince = t
            }
            return output
        }
        output.append(announce(start: start, at: t, carbs: carbs, timeZone: input.timeZone))
        return output
    }

    private func announce(start: Date, at t: Date, carbs: Double, timeZone: TimeZone) -> MealDetection {
        state.lastAlarm = t
        let detection = MealDetection(detector: id, estimatedStart: start, detectedAt: t, carbs: carbs,
                                      confidence: min(1, max(0.3, carbs / 60)))
        if settings.sizeCorrection {
            state.pending.append(Pending(detection: detection, startIndexTime: start,
                                         reviseAt: t.addingTimeInterval(75 * 60),
                                         moment: Self.moment(at: start, timeZone: timeZone)))
        }
        return detection
    }

    private func resetCusum() {
        state.gPlus = 0
        state.paperG = 0
        state.positiveRun = 0
    }

    private func record(_ snapshot: Snapshot) {
        state.history.append(snapshot)
        if state.history.count > Self.historyLength { state.history.removeFirst(state.history.count - Self.historyLength) }
    }

    /// Correction de taille : 75 min après la détection, intégrale lissée sur [début ; maintenant], rétrécie vers
    /// les glucides habituels du moment, pondérée par l'incertitude du filtre.
    private func revise(at t: Date, input: MealDetectorInput) -> [MealDetection] {
        guard settings.sizeCorrection, let model else { return [] }
        var out: [MealDetection] = []
        var kept: [Pending] = []
        for pending in state.pending {
            guard t >= pending.reviseAt else { kept.append(pending); continue }
            guard let (estimate, variance) = smoothedCarbs(from: pending.startIndexTime, to: t, model: model) else { continue }
            var revised = estimate
            if let moment = pending.moment, let usual = input.usualCarbs[moment], usual > 0 {
                let habitVariance = pow(0.35 * usual, 2)
                let w = habitVariance / (habitVariance + max(variance, 1))
                revised = w * estimate + (1 - w) * usual
            }
            var d = pending.detection
            d.revisedCarbs = max(revised, d.carbs ?? 0)
            out.append(d)
        }
        state.pending = kept
        return out
    }

    /// Lisseur de Rauch-Tung-Striebel à intervalle fixe sur la mémoire ; renvoie l'intégrale du taux de glucides
    /// lissé (g) entre `from` et `to`, et sa variance approchée.
    func smoothedCarbs(from: Date, to: Date, model: MealStateModel) -> (Double, Double)? {
        let window = state.history.filter { $0.time <= to }
        guard let last = window.last else { return nil }
        let n = MealStateModel.n
        var xs = last.xFilt
        var ps = Matrix(rows: n, cols: n, values: last.pFilt)
        var rates: [(rate: Double, variance: Double)] = []
        if last.time >= from { rates.append((xs[5], ps[5, 5])) }
        for i in stride(from: window.count - 2, through: 0, by: -1) {
            let cur = window[i], next = window[i + 1]
            guard cur.time >= from.addingTimeInterval(-1) else { break }
            let pf = Matrix(rows: n, cols: n, values: cur.pFilt)
            let pp = Matrix(rows: n, cols: n, values: next.pPred)
            guard let ppInv = pp.inverse ?? (pp + Matrix.identity(n) * 1e-9).inverse else { return nil }
            let c = pf * model.ad.transposed * ppInv
            let dx = zip(xs, next.xPred).map(-)
            let corr = c.multiply(dx)
            xs = zip(cur.xFilt, corr).map(+)
            ps = (pf + c * (ps - pp) * c.transposed).symmetrized
            rates.append((xs[5], max(0, ps[5, 5])))
        }
        // Niveau d'avant le repas : taux lissé au début estimé (le plus ancien de la fenêtre).
        let baseline = rates.last?.rate ?? 0
        let dt = MealStateModel.step
        let total = rates.reduce(0) { $0 + max(0, $1.rate - baseline) * dt }
        let variance = rates.reduce(0) { $0 + $1.variance * dt * dt }
        return (total, variance)
    }

    /// Nuit : 0 h – 6 h, heure locale.
    static func isNight(_ date: Date, timeZone: TimeZone) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.component(.hour, from: date) < 6
    }

    /// Probabilité qu'un repas commence vers `date` (0 à 1) : noyau gaussien (σ = 30 min) autour des heures
    /// habituelles du type de jour.
    public static func mealProbability(at date: Date, habits: [MealHabit], timeZone: TimeZone) -> Double {
        let kind = DayKind.of(date, timeZone: timeZone)
        var best = 0.0
        for habit in habits where habit.dayKind == kind {
            guard let start = MealPlanner.startDate(habit, on: date, timeZone: timeZone) else { continue }
            let minutes = date.timeIntervalSince(start) / 60
            best = max(best, exp(-minutes * minutes / (2 * 30 * 30)))
        }
        return best
    }

    static func moment(at date: Date, timeZone: TimeZone) -> MealMoment {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute], from: date)
        switch (c.hour ?? 0) * 60 + (c.minute ?? 0) {
        case 300..<600: return .breakfast
        case 600..<690: return .morningSnack
        case 690..<870: return .lunch
        case 870..<1110: return .afternoonSnack
        case 1110..<1290: return .dinner
        default: return .eveningSnack
        }
    }

    public func exportState() -> Data? { try? JSONEncoder().encode(state) }

    public func importState(_ data: Data) {
        if let s = try? JSONDecoder().decode(State.self, from: data), s.x.count == MealStateModel.n {
            state = s
        }
    }
}


/// Le fichier absent et le fichier invalide ont le même repli, mais pas le même diagnostic.
public enum MealCalibrationRead: Equatable, Sendable {
    case absent, unreadable, loaded(MealDetectorSettings)
    public var settings: MealDetectorSettings {
        if case .loaded(let s) = self { return s }
        return .default
    }
    public static func read(from url: URL = MealDetectorSettings.defaultURL) -> Self {
        do {
            let s = try JSONDecoder().decode(MealDetectorSettings.self, from: Data(contentsOf: url))
            return .loaded(MealDetectorSettings(version: s.version, base: s.base, validated: s.validated,
                                               calibratedAt: s.calibratedAt, comparison: s.comparison))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .absent
        } catch { return .unreadable }
    }
    var label: String {
        switch self {
        case .absent: return "Le fichier de calibrage est absent. Les réglages par défaut s’appliquent."
        case .unreadable: return "Le fichier de calibrage est illisible. Les réglages par défaut s’appliquent."
        case .loaded(let s):
            let day = s.calibratedAt.map { " du " + $0.formatted(date: .numeric, time: .omitted) } ?? " sans date"
            return "Calibrage de version \(s.version)" + day + (s.validated ? " validé." : " non validé.")
        }
    }
}
