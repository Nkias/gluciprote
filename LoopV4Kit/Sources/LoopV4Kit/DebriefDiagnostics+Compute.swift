// Diagnostic du débrief : calcul (sorti de DebriefDiagnostics.swift).
import Foundation

extension DebriefDiagnostics {
    // MARK: - Calcul

    /// - Parameters:
    ///   - inputs: entrées des boucles enregistrées (la veille, le jour et le lendemain suffisent).
    ///   - history: corrections proposées ; celles des 7 jours du débrief sont reprises.
    ///   - now: heure du calcul ; nil = jour terminé (toutes les fenêtres de repas sont écoulées).
    public static func compute(day: Date, timeZone tz: TimeZone, journal: GhostJournal, inputs allInputs: [GhostInput],
                               settings: AlgorithmSettings, versions: [AlgorithmSettings],
                               history: [SettingsVersionRecord], now realNow: Date? = nil,
                               insulinEntries: [InsulinLogEntry]? = nil) -> DebriefDiagnostics {
        let cal = DebriefSchedule.calendar(tz)
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        let match = GhostJournal.matchMinutes * 60
        // `now` : fenêtres des repas écoulées (un repas de 23 h 10 se juge après minuit) ; `dayNow` : comptes du jour.
        let now = realNow ?? .distantFuture
        let dayNow = min(now, end)
        let hm = timeFormatter(tz)
        func time(_ d: Date) -> String { hm.string(from: d) }

        let decisions = journal.decisions(from: start, to: end, timeZone: tz)
        // Fenêtres des repas (± 60 min) : boucles d'1 h avant à 1 h après le jour.
        let around = journal.decisions(from: start.addingTimeInterval(-match), to: end.addingTimeInterval(match),
                                       timeZone: tz)
        let comparison = journal.comparison(on: start, timeZone: tz)
        let inputs = allInputs.filter { $0.date >= start.addingTimeInterval(-3600) && $0.date < end.addingTimeInterval(match) }
            .sorted { $0.date < $1.date }
        var inputAt: [TimeInterval: GhostInput] = [:]
        for i in inputs { inputAt[i.date.timeIntervalSinceReferenceDate] = i }

        // Glycémies du jour (montées, trous) : toutes celles vues par les boucles, sinon une par décision.
        var byDate: [TimeInterval: GlucosePoint] = [:]
        for i in inputs { for p in i.glucose where p.mgdl.isFinite { byDate[p.date.timeIntervalSinceReferenceDate] = p } }
        if byDate.isEmpty {
            for d in around { if let g = d.glucose, g.isFinite { byDate[d.date.timeIntervalSinceReferenceDate] = GlucosePoint(date: d.date, mgdl: g) } }
        }
        let series = byDate.values.sorted { $0.date < $1.date }
        /// Glycémies vues par le moteur à cette boucle : celles de son entrée (une mesure rattrapée plus tard n'y
        /// est pas), sinon la série du jour.
        func seen(_ d: GhostDecision) -> [GlucosePoint] {
            guard let input = inputAt[d.date.timeIntervalSinceReferenceDate] else { return series.filter { $0.date <= d.date } }
            return input.glucose.filter { $0.mgdl.isFinite && $0.date <= d.date }.sorted { $0.date < $1.date }
        }

        // Réglages en vigueur à une boucle : version notée dans la décision (« v4-2.6 » → 6).
        let byVersion = Dictionary(versions.map { ($0.version, $0) }, uniquingKeysWith: { _, b in b })
        func settingsFor(_ d: GhostDecision?) -> AlgorithmSettings {
            guard let label = d?.algorithmVersion, let dot = label.lastIndex(of: "."),
                  let v = Int(label[label.index(after: dot)...]) else {
                return d == nil ? settings : (byVersion[AlgorithmSettings.default.version] ?? .default)
            }
            return byVersion[v] ?? settings
        }
        // Habitudes à une heure donnée : repas vus par la dernière entrée enregistrée avant cette heure.
        var habitsCache: [String: [MealHabit]] = [:]
        func habits(at date: Date, _ s: AlgorithmSettings, _ zone: TimeZone) -> [MealHabit] {
            guard let input = inputs.last(where: { $0.date <= date }) ?? inputs.first else { return [] }
            let key = "\(input.meals.count)-\(input.meals.map(\.date).max()?.timeIntervalSinceReferenceDate ?? 0)-"
                + "\(input.meals.reduce(0) { $0 + ($1.carbs.isFinite ? $1.carbs : 0) })-\(s.version)-\(zone.identifier)-"
                + "\(cal.component(.day, from: date))"
            if let cached = habitsCache[key] { return cached }
            let h = MealHabits.habits(meals: input.meals, glucose: input.glucose, now: date, timeZone: zone, settings: s)
            habitsCache[key] = h
            return h
        }
        func vacations(at date: Date) -> [VacationPeriod] {
            (inputs.last(where: { $0.date <= date }) ?? inputs.first)?.vacations ?? []
        }

        // Trace de la détection à une boucle : même règle et même ordre que `MealPlanner.step` pour un nouvel
        // épisode (verrou d'abord, puis petit-déjeuner manuel, puis pente), dans le fuseau de la boucle.
        func trace(_ d: GhostDecision) -> LoopTrace {
            let date = d.date
            let s = settingsFor(d)
            let zone = inputAt[date.timeIntervalSinceReferenceDate]?.timeZone ?? tz
            let points = seen(d)
            let slope = SafetyLocks.glucoseSlope(points, over: 15, at: date)
            let kind = DayKind.of(date, timeZone: zone)
            let manual = MealPlanner.manualBreakfastReason(date, timeZone: zone, vacations: vacations(at: date))
            let known = habits(at: date, s, zone)
            let todays = known.filter { $0.dayKind == kind }.compactMap { h -> (MealHabit, Date)? in
                MealPlanner.startDate(h, on: date, timeZone: zone).map { (h, $0) }
            }
            let manualWindow = manual != nil && todays.contains { h, start in
                h.moment == .breakfast && date >= start.addingTimeInterval(-max(s.preBolusLead, MealPlanner.windowBefore) * 60)
                    && date <= start.addingTimeInterval(MealPlanner.windowAfter * 60)
            }
            let inWindow = todays.contains { h, start in
                !(manual != nil && h.moment == .breakfast) && MealPlanner.isInWindow(date, start: start)
            }
            let threshold = inWindow ? s.riseSlopeInWindow : s.riseSlope
            let glucose = d.glucose ?? points.last?.mgdl
            let confirmed = slope.map { $0 >= threshold && (inWindow || (glucose ?? 0) > MealPlanner.detectionGlucose) } ?? false
            let evaluated = !(d.reason.contains("journal illisible") || d.reason.contains("journal non enregistré"))
            let locks = d.locks.map(\.rawValue)
            let unknownWindow = known.isEmpty ? " (fenêtre habituelle inconnue : entrées des boucles absentes)" : ""
            let slopeText: String
            if let slope {
                slopeText = slope < threshold ? "pente sous le seuil" + unknownWindow
                    : !confirmed ? "pente au-dessus du seuil mais glycémie ≤ \(MealReview.number(MealPlanner.detectionGlucose)) hors fenêtre habituelle" + unknownWindow
                    : "montée confirmée"
            } else {
                slopeText = "pente incalculable (pas assez de mesures sur 15 min)"
            }
            let result: String
            if d.detectedMeal != nil {
                result = d.alert == .unusualTime ? "montée hors des heures habituelles : alerte, aucune dose"
                    : "épisode ouvert : repas repéré"
            } else if d.episode != nil {
                result = "épisode de repas déjà en cours"
            } else if !evaluated {
                result = "détection non évaluée : journal illisible ou non enregistré (aucune dose de repas pendant 6 h)"
            } else if !d.locks.isEmpty {
                result = (confirmed ? "montée confirmée, mais verrou" : "\(slopeText) ; verrou")
                    + " \(locks.joined(separator: ", ")) : aucun épisode ne s'ouvre sous verrou"
                    + (manualWindow ? " ; petit-déjeuner manuel de toute façon" : "")
            } else if manualWindow {
                result = "petit-déjeuner manuel (\(manual ?? "")) : détection désactivée"
            } else if confirmed {
                result = "montée confirmée sans épisode (estimation du bolus indisponible, ou écart entre cette trace et le moteur)"
            } else {
                result = slopeText
            }
            return LoopTrace(time: time(date), glucose: glucose.flatMap(DebriefExport.r), slope15: slope.flatMap(DebriefExport.r),
                             threshold: threshold, inUsualWindow: inWindow, locks: locks, result: result,
                             confirmed: confirmed, manualBreakfast: manualWindow ? manual : nil, evaluated: evaluated)
        }
        var traceCache: [Int: LoopTrace] = [:]
        func traces(from: Date, to: Date) -> [(GhostDecision, LoopTrace)] {
            around.indices.filter { around[$0].date >= from && around[$0].date <= to }.map { i in
                if let t = traceCache[i] { return (around[i], t) }
                let t = trace(around[i])
                traceCache[i] = t
                return (around[i], t)
            }
        }

        // Trous : capteur (glycémies) et boucles (décisions), plus de 30 min, jusqu'à l'heure du calcul.
        var gaps: [Gap] = []
        func addGaps(_ kind: String, _ dates: [Date]) {
            let points = [start] + dates.filter { $0 >= start && $0 < dayNow } + [dayNow]
            for (a, b) in zip(points, points.dropFirst()) where b.timeIntervalSince(a) > gapMinutes * 60 {
                gaps.append(Gap(kind: kind, from: time(a), to: b >= end ? "24:00" : time(b),
                                minutes: (b.timeIntervalSince(a) / 60).rounded()))
            }
        }
        addGaps("capteur", series.map(\.date))
        addGaps("boucles", decisions.map(\.date))
        let sensorGaps = gaps.filter { $0.kind == "capteur" }
        /// Boucles absentes pendant une période : cette partie n'a pas été vue par le fantôme.
        func loopGaps(_ from: Date, _ to: Date) -> String {
            let dates = around.map(\.date)
            let bounded = [from] + dates.filter { $0 > from && $0 < to } + [min(to, now)]
            let missing = zip(bounded, bounded.dropFirst()).filter { $0.1.timeIntervalSince($0.0) > gapMinutes * 60 }
            guard !missing.isEmpty else { return "" }
            return " ; aucune boucle " + missing.map { a, b in
                "de \(time(dates.last { $0 <= a } ?? a)) à \(time(dates.first { $0 >= b } ?? b))"
            }.joined(separator: ", ") + " : cette partie n'a pas été vue par le fantôme"
        }
        /// Trou de capteur pendant une fenêtre ; bornes réelles (dernière mesure avant, première après), jamais
        /// au-delà de l'heure du calcul (une mesure en retard n'est pas un trou).
        func sensorGap(covering from: Date, _ to: Date) -> Gap? {
            let lo = from.addingTimeInterval(-gapMinutes * 60), hi = min(to.addingTimeInterval(gapMinutes * 60), now)
            let dates = series.map(\.date)
            let bounded = [dates.last { $0 < lo } ?? lo] + dates.filter { $0 >= lo && $0 <= hi } + [hi]
            for (a, b) in zip(bounded, bounded.dropFirst()) where b.timeIntervalSince(a) > gapMinutes * 60 && b > from && a < to {
                let after = dates.first { $0 >= b } ?? b
                return Gap(kind: "capteur", from: time(a), to: time(after), minutes: (after.timeIntervalSince(a) / 60).rounded())
            }
            return nil
        }

        // Repas saisis : un par repas de la comparaison du jour (source des compteurs saisis / repérés / manqués).
        let enteredMeals = comparison.detections.map { row -> EnteredMeal in
            let meal = row.entered
            let s = settingsFor(around.last { $0.date <= meal.date } ?? around.first)
            let zone = inputs.last { $0.date <= meal.date }?.timeZone ?? tz
            let kind = DayKind.of(meal.date, timeZone: zone)
            let habit = habits(at: meal.date, s, zone).first { $0.moment == meal.moment && $0.dayKind == kind }
            let usual = habit.flatMap { MealPlanner.startDate($0, on: meal.date, timeZone: zone) }
            let realFrom = meal.date.addingTimeInterval(-realDoseBefore * 60), realTo = meal.date.addingTimeInterval(realDoseAfter * 60)
            let real = GhostRealDoses.resolve(
                entries: insulinEntries,
                fallback: GhostRealDoses.fromDecisions(around.filter { $0.date >= realFrom && $0.date <= realTo }),
                from: realFrom, to: realTo).map(\.units).reduce(0, +)
            var m = EnteredMeal(moment: meal.moment.rawValue, time: time(meal.date), enteredCarbs: DebriefExport.r(meal.carbs) ?? 0,
                                ghostLowEstimate: habit.flatMap { DebriefExport.r($0.estimatedCarbs) },
                                realUnits: DebriefExport.r(real) ?? 0, status: .missed, reason: "",
                                detectionDelayMinutes: nil, carbError: nil, maxSlope15: nil, maxSlopeTime: nil,
                                threshold: nil, thresholdParameter: nil, inUsualWindow: nil,
                                usualTime: usual.map(time), locks: [])
            if let delay = row.delayMinutes {
                m.status = .detected
                m.detectionDelayMinutes = DebriefExport.r(delay)
                m.carbError = row.carbError.flatMap(DebriefExport.r)
                m.reason = "repéré \(MealReview.number(abs(delay))) min " + (delay >= 0 ? "après" : "avant") + " la saisie"
                    + (row.carbError.map { " ; glucides estimés − saisis : \(MealReview.number($0)) g" } ?? "")
                return m
            }
            let windowStart = meal.date.addingTimeInterval(-match), windowEnd = meal.date.addingTimeInterval(match)
            let window = traces(from: windowStart, to: windowEnd)
            m.locks = Array(Set(window.flatMap { $0.0.locks.map(\.rawValue) })).sorted { lockOrder($0) < lockOrder($1) }
            if now < windowEnd {
                m.status = .unanalysable
                m.reason = "fenêtre d'analyse pas encore écoulée (jusqu'à \(time(windowEnd)))"
                return m
            }
            guard !window.isEmpty else {
                m.status = .unanalysable
                m.reason = "aucune boucle enregistrée de \(time(windowStart)) à \(time(windowEnd))"
                return m
            }
            let best = window.filter { $0.1.slope15 != nil }.max { ($0.1.slope15 ?? 0) < ($1.1.slope15 ?? 0) }
            if let best {
                m.maxSlope15 = best.1.slope15
                m.maxSlopeTime = best.1.time
                m.threshold = best.1.threshold
                m.thresholdParameter = best.1.inUsualWindow ? "riseSlopeInWindow" : "riseSlope"
                m.inUsualWindow = best.1.inUsualWindow
            }
            if let gap = sensorGap(covering: meal.date.addingTimeInterval(-15 * 60), windowEnd) {
                m.status = .unanalysable
                m.reason = "trou de capteur de \(gap.from) à \(gap.to) (\(MealReview.number(gap.minutes)) min) pendant la fenêtre du repas"
                return m
            }
            if window.allSatisfy({ !$0.1.evaluated }) {
                m.status = .unanalysable
                m.reason = window[0].1.result
                return m
            }
            m.reason = explain(window.map(\.1), best: best?.1) + loopGaps(windowStart, windowEnd)
            if best == nil { m.status = .unanalysable }
            return m
        }

        // Fausses détections : celles que l'appariement du journal n'a rattachées à aucun repas saisi.
        let falseDetections = comparison.falseDetectionMeals
            .map { FalseDetection(time: time($0.start), estimatedCarbs: DebriefExport.r($0.estimatedCarbs) ?? 0) }

        // Verrous : valeur mesurée à chaque boucle verrouillée.
        var lockedLoops: [LockedLoop] = []
        var lockValues: [String: [(Date, Double?, String)]] = [:]
        for d in decisions where !d.locks.isEmpty {
            let input = inputAt[d.date.timeIntervalSinceReferenceDate]
            for lock in d.locks {
                let m = measure(lock, decision: d, input: input, series: series)
                lockedLoops.append(LockedLoop(time: time(d.date), code: lock.rawValue, measured: m.text,
                                              threshold: m.threshold, documented: m.documented))
                lockValues[lock.rawValue, default: []].append((d.date, m.value, m.text))
            }
        }
        var lockPeriods: [LockPeriod] = []
        for code in lockValues.keys.sorted(by: { lockOrder($0) < lockOrder($1) }) {
            var run: [(Date, Double?, String)] = []
            func flush() {
                guard let first = run.first, let last = run.last else { return }
                let values = run.compactMap(\.1)
                let measured: String
                if !values.isEmpty, let lo = values.min(), let hi = values.max() {
                    measured = lo == hi ? MealReview.number(lo) : "de \(MealReview.number(lo)) à \(MealReview.number(hi))"
                } else {
                    var seen: [String] = []
                    for (_, _, text) in run where !seen.contains(text) { seen.append(text) }
                    measured = seen.prefix(3).joined(separator: " | ") + (seen.count > 3 ? " | …" : "")
                }
                lockPeriods.append(LockPeriod(code: code, from: time(first.0), to: time(last.0), loops: run.count,
                                              measured: measured))
                run = []
            }
            for entry in lockValues[code] ?? [] {
                if let last = run.last, entry.0.timeIntervalSince(last.0) > lockPeriodGap * 60 { flush() }
                run.append(entry)
            }
            flush()
        }

        // Montées de plus de 40 mg/dL en 60 min (glycémies du jour), fusionnées. Fenêtre glissante : `upper`
        // n'avance jamais en arrière.
        let day = series.filter { $0.date >= start && $0.date < end }
        var spans: [(Int, Int)] = []
        var upper = 0
        for i in day.indices {
            let limit = day[i].date.addingTimeInterval(riseMinutes * 60)
            upper = max(upper, i)
            while upper + 1 < day.count && day[upper + 1].date <= limit { upper += 1 }
            guard upper > i else { continue }
            var j = i + 1
            for k in (i + 1)...upper where day[k].mgdl > day[j].mgdl { j = k }
            guard day[j].mgdl - day[i].mgdl > riseDelta else { continue }
            if let last = spans.last, i <= last.1 { spans[spans.count - 1].1 = max(last.1, j) } else { spans.append((i, j)) }
        }
        let rises = spans.map { span -> Rise in
            let segment = Array(day[span.0...span.1])
            let peak = segment.max { $0.mgdl < $1.mgdl } ?? segment[segment.count - 1]
            let low = segment.filter { $0.date <= peak.date }.min { $0.mgdl < $1.mgdl } ?? segment[0]
            let loops = traces(from: low.date.addingTimeInterval(-15 * 60), to: peak.date)
            let meal = comparison.detections.map(\.entered).first {
                $0.date >= low.date.addingTimeInterval(-match) && $0.date <= peak.date
            }
            let best = loops.filter { $0.1.slope15 != nil }.max { ($0.1.slope15 ?? 0) < ($1.1.slope15 ?? 0) }
            var result = loops.first { $0.0.detectedMeal != nil }.map { "repérée à \($0.1.time)" }
                ?? (loops.isEmpty ? "aucune boucle enregistrée pendant la montée" : explain(loops.map(\.1), best: best?.1))
            result += loopGaps(low.date, peak.date)
            if meal == nil { result += " ; aucun repas saisi : demander à la personne si elle a mangé (repas non saisi ?)" }
            return Rise(from: time(low.date), to: time(peak.date), fromGlucose: DebriefExport.r(low.mgdl) ?? 0,
                        toGlucose: DebriefExport.r(peak.mgdl) ?? 0,
                        enteredMeal: meal.map { "\($0.moment.rawValue) \(time($0.date)) (\(MealReview.number($0.carbs)) g)" },
                        result: result, loops: loops.map(\.1))
        }

        // Heures habituelles (réglages en vigueur, décalage appliqué) et petit-déjeuner manuel.
        let reference = min(dayNow, end.addingTimeInterval(-1))
        let current = habits(at: reference, settings, tz)
        let usualTimes = current.compactMap { h -> UsualTime? in
            guard let startDate = MealPlanner.startDate(h, on: reference, timeZone: tz) else { return nil }
            return UsualTime(moment: h.moment.rawValue, dayKind: h.dayKind.rawValue, time: time(startDate),
                             offsetMinutes: settings.value(of: AlgorithmSettings.offsetPrefix + h.moment.rawValue) ?? 0,
                             window: "\(time(startDate.addingTimeInterval(-MealPlanner.windowBefore * 60)))–"
                                + time(startDate.addingTimeInterval(MealPlanner.windowAfter * 60)),
                             knownMeals: h.knownMeals, insufficientHistory: h.insufficientHistory,
                             lowCarbs: DebriefExport.r(h.estimatedCarbs) ?? 0, usualRise: DebriefExport.r(h.usualRise) ?? 0)
        }
        let noon = start.addingTimeInterval(12 * 3600)
        let manualReason = MealPlanner.manualBreakfastReason(noon, timeZone: tz, vacations: vacations(at: noon))
        let breakfast = current.first { $0.moment == .breakfast && $0.dayKind == DayKind.of(noon, timeZone: tz) }
            .flatMap { MealPlanner.startDate($0, on: noon, timeZone: tz) }
        let manualBreakfast = ManualBreakfast(
            applies: manualReason != nil, reason: manualReason, disablesDetection: manualReason != nil,
            manualMoments: manualReason != nil ? ["breakfast"] : [],
            window: manualReason == nil ? nil : breakfast.map {
                "\(time($0.addingTimeInterval(-max(settings.preBolusLead, MealPlanner.windowBefore) * 60)))–"
                    + time($0.addingTimeInterval(MealPlanner.windowAfter * 60))
            })

        // Effet des corrections des 7 jours du débrief sur le rejeu.
        let weekStart = cal.date(byAdding: .day, value: -(DailyDebrief.weekDays - 1), to: start) ?? start
        let full = DateFormatter()
        full.locale = Locale(identifier: "en_US_POSIX")
        full.calendar = Calendar(identifier: .gregorian)
        full.timeZone = tz
        full.dateFormat = "yyyy-MM-dd HH:mm"
        let week = history.filter { $0.date >= weekStart && $0.date < end && $0.origin == .claude && !$0.changes.isEmpty }
            .sorted { $0.date < $1.date }
        func changesText(_ h: SettingsVersionRecord) -> String {
            h.changes.map { "\($0.parameter) \(DailyDebrief.exact($0.from)) → \(DailyDebrief.exact($0.to))" }
                .joined(separator: ", ")
        }
        let replayEffects = week.map { h -> ReplayEffect in
            let (noEffect, effect) = replayEffect(h)
            return ReplayEffect(date: full.string(from: h.date), changes: changesText(h), accepted: h.accepted,
                                queued: h.queued, changedLoops: h.changedLoops, extraGhostUnits: h.extraGhostUnits.flatMap(DebriefExport.r),
                                noEffect: noEffect, effect: effect)
        }

        // Contrôles. Un KO bloque (Claude le signale et répond {"changes":[]}) ; NON MESURÉ et INFO informent.
        var checks: [Check] = []
        func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n > 1 ? "s" : "")" }

        // 1. Repas : ceux du fichier de Gluciprote (vus par la dernière boucle) contre ceux exportés.
        let exported = comparison.detections.map(\.entered)
        let statuses = [MealStatus.detected, .missed, .unanalysable].compactMap { s -> String? in
            let c = enteredMeals.filter { $0.status == s }.count
            return c == 0 ? nil : "\(c) \(s.rawValue)\(c > 1 ? "s" : "")"
        }.joined(separator: ", ")
        let exportedText = plural(exported.count, "exporté") + " avec statut et raison" + (statuses.isEmpty ? "" : " (\(statuses))")
        if let last = inputs.last {
            func same(_ a: MealRecord, _ b: MealRecord) -> Bool {
                if let x = a.id, let y = b.id { return x == y }
                return abs(a.date.timeIntervalSince(b.date)) < 60 && a.moment == b.moment
            }
            let source = last.meals.filter { $0.date >= start && $0.date < end && $0.carbs.isFinite && $0.carbs > 0 }
            let missing = source.filter { m in !exported.contains { same($0, m) } }
            let extra = exported.filter { m in !source.contains { same($0, m) } }
            var detail = "\(plural(source.count, "saisi")) dans Gluciprote, " + exportedText
            if !missing.isEmpty { detail += " ; absents de l'export : " + missing.map { "\($0.moment.rawValue) \(time($0.date))" }.joined(separator: ", ") }
            if !extra.isEmpty { detail += " ; exportés mais absents de Gluciprote (supprimés ?) : " + extra.map { "\($0.moment.rawValue) \(time($0.date))" }.joined(separator: ", ") }
            checks.append(Check(name: "Repas saisis = repas exportés", state: missing.isEmpty && extra.isEmpty ? .ok : .ko,
                                detail: detail))
        } else {
            checks.append(Check(name: "Repas saisis = repas exportés", state: exported.isEmpty ? .unmeasured : .ok,
                                detail: "\(plural(comparison.mealsEntered, "saisi")) d'après le journal, " + exportedText
                                    + " ; entrées des boucles absentes : pas de recoupement avec Gluciprote"))
        }

        // 2. Verrous : chaque boucle verrouillée porte la valeur mesurée. Une entrée absente (donnée non finie,
        // ligne coupée) au-delà de 5 % des boucles verrouillées : KO.
        let lockedTimes = Set(lockedLoops.map(\.time))
        let undocumentedTimes = Set(lockedLoops.filter { !$0.documented }.map(\.time))
        let lockCodes = Set(decisions.flatMap { $0.locks.map(\.rawValue) })
        let share = lockedTimes.isEmpty ? 0 : Double(undocumentedTimes.count) / Double(lockedTimes.count)
        let perCode = lockCodes.sorted { lockOrder($0) < lockOrder($1) }
            .map { c in "\(c) : \(lockedLoops.filter { $0.code == c }.count)" }.joined(separator: ", ")
        checks.append(Check(
            name: "Verrous tous documentés",
            state: lockCodes.isSubset(of: Set(legend.map(\.code))) && share <= maxUndocumentedShare ? .ok : .ko,
            detail: lockCodes.isEmpty ? "aucun verrou actif ce jour-là"
                : "légende complète ; \(plural(lockedTimes.count, "boucle")) verrouillée\(lockedTimes.count > 1 ? "s" : "") (\(perCode))"
                    + (undocumentedTimes.isEmpty ? ", valeur mesurée contre le seuil pour chacune"
                        : " ; \(plural(undocumentedTimes.count, "boucle")) sans valeur mesurée (entrée non enregistrée) : "
                            + undocumentedTimes.sorted().prefix(5).joined(separator: ", ")
                            + (undocumentedTimes.count > 5 ? ", …" : ""))))

        // 3. Trous de capteur : listés (un repas touché est « non analysable »).
        checks.append(Check(
            name: "Trous de capteur listés", state: series.isEmpty ? .unmeasured : .ok,
            detail: series.isEmpty ? "aucune glycémie"
                : sensorGaps.isEmpty ? "aucun trou de plus de \(MealReview.number(gapMinutes)) min"
                : sensorGaps.map { "\($0.from) → \($0.to) (\(MealReview.number($0.minutes)) min)" }.joined(separator: ", ")))

        // 4. Rejeu : la dernière correction décide. Mesurée sans effet et de moins de 26 h → KO (le rejeu ne peut
        // pas juger ce paramètre aujourd'hui) ; plus ancienne → INFO, pour ne pas bloquer des jours entiers ;
        // non mesurée → NON MESURÉ. Les autres corrections des 7 jours sont rappelées.
        let unmeasured = week.filter { $0.changedLoops == nil }
        let noEffect = week.filter { $0.changedLoops == 0 }
        let replayState: Check.State
        var replayDetail: String
        if let last = week.last {
            let lastText = "dernière correction (\(changesText(last)), \(full.string(from: last.date)))"
            switch last.changedLoops {
            case 0? where last.date >= dayNow.addingTimeInterval(-recentReplayHours * 3600):
                replayState = .ko
                replayDetail = lastText + " : aucune dose du fantôme ne change au rejeu ; le rejeu ne peut pas juger ce "
                    + "paramètre, ne pas le re-proposer pour le même motif"
            case 0?:
                replayState = .info
                replayDetail = lastText + " : sans effet au rejeu (il y a plus de \(MealReview.number(recentReplayHours)) h)"
            case let changed?:
                replayState = .ok
                replayDetail = lastText + " : \(plural(changed, "boucle")) modifiée\(changed > 1 ? "s" : "") au rejeu"
            case nil:
                replayState = .unmeasured
                replayDetail = lastText + " : effet non mesuré (enregistrée avant cette mesure) ; un temps dans la cible "
                    + "identique avant/après ne prouve pas l'absence d'effet"
            }
            let earlierNoEffect = noEffect.filter { $0.date != last.date }
            let earlierUnmeasured = unmeasured.filter { $0.date != last.date }
            if !earlierNoEffect.isEmpty {
                replayDetail += " ; avant, sans effet : " + earlierNoEffect.map { "\(changesText($0)) (\(full.string(from: $0.date)))" }
                    .joined(separator: " ; ")
            }
            if !earlierUnmeasured.isEmpty {
                replayDetail += " ; avant, effet non mesuré : \(plural(earlierUnmeasured.count, "correction"))"
            }
        } else {
            replayState = .ok
            replayDetail = "aucune correction proposée sur 7 jours"
        }
        checks.append(Check(name: "Rejeu sensible aux paramètres proposés", state: replayState, detail: replayDetail))

        // Information : boucles enregistrées contre attendues.
        let expected = Int((max(0, dayNow.timeIntervalSince(start)) / 300).rounded(.down))
        let loopGapsOfDay = gaps.filter { $0.kind == "boucles" }
        checks.append(Check(
            name: "Boucles enregistrées", state: .info,
            detail: "\(plural(decisions.count, "boucle")) sur environ \(expected) attendue\(expected > 1 ? "s" : "") (une toutes les 5 min)"
                + (loopGapsOfDay.isEmpty ? "" : " ; sans boucle : " + loopGapsOfDay.map { "\($0.from) → \($0.to)" }.joined(separator: ", "))))

        return DebriefDiagnostics(
            checks: checks, loops: decisions.count, expectedLoops: expected, enteredMeals: enteredMeals,
            falseDetections: falseDetections, lockLegend: legend, lockPeriods: lockPeriods, lockedLoops: lockedLoops,
            rises: rises, gaps: gaps, usualTimes: usualTimes, manualBreakfast: manualBreakfast,
            replayEffects: replayEffects)
    }
}
