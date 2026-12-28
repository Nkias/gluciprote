import XCTest
@testable import LoopV4Kit

/// V106 lot F : quantité de référence du repas habituel (moyenne des repas déclarés sur 60 jours), proposée à la
/// sélection « Je mange, repas habituel ». Données fictives.
final class HabitualReferenceTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/Paris")!
    /// Mercredi 10 juin 2026, 11 h 00 (jour de semaine, hors jours fériés).
    private lazy var now = date(2026, 6, 10, 11, 0)

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    /// Repas à 12 h 30, `days` jours avant le 10 juin.
    private func lunch(_ days: Int, _ carbs: Double, moment: MealMoment = .lunch, id: String? = nil) -> MealRecord {
        MealRecord(date: date(2026, 6, 10, 12, 30).addingTimeInterval(-Double(days) * 86400), carbs: carbs, moment: moment,
                   id: id)
    }

    private func reference(_ meals: [MealRecord], now: Date? = nil) -> HabitualReference? {
        HabitualReference.of(.lunch, meals: meals, now: now ?? self.now, timeZone: zone)
    }

    // Jours de semaine avant le 10/06 : 1 (9/06), 2, 5, 6, 7, 8, 9 ; week-end : 3 (7/06), 4 (6/06), 10, 11.
    private var weekdayLunches: [MealRecord] { [lunch(1, 40), lunch(2, 50), lunch(5, 60), lunch(6, 70), lunch(7, 83)] }

    // MARK: Moyenne

    func testMeanOfSameDayKindRoundedToTheGram() {
        // (40 + 50 + 60 + 70 + 83) / 5 = 60,6 : 61 g. Les repas du week-end (200 g) sont écartés.
        let meals = weekdayLunches + [lunch(3, 200), lunch(4, 200)]
        XCTAssertEqual(reference(meals), HabitualReference(carbs: 61, meals: 5, sameDayKind: true))
    }

    func testWeekendAndPublicHolidayUseTheirOwnMeals() {
        // Samedi 6 juin 2026 : samedis, dimanches et lundi de Pentecôte (25 mai) forment le même type de jour.
        let saturday = date(2026, 6, 6, 11, 0)
        let weekend = [(5, 31, 100.0), (5, 30, 110.0), (5, 25, 120.0), (5, 24, 130.0), (5, 23, 140.0)].map {
            MealRecord(date: date(2026, $0.0, $0.1, 12, 30), carbs: $0.2, moment: .lunch)
        }
        let weekdays = [(6, 5), (6, 4), (6, 3), (6, 2), (6, 1)].map {
            MealRecord(date: date(2026, $0.0, $0.1, 12, 30), carbs: 50, moment: .lunch)
        }
        XCTAssertEqual(reference(weekend + weekdays, now: saturday), HabitualReference(carbs: 120, meals: 5, sameDayKind: true))
    }

    func testFallbackToMomentUnderFiveMealsOfTheDayKind() {
        // 4 repas de semaine seulement : tous les jours, (40 + 50 + 60 + 70 + 100) / 5 = 64.
        let meals = [lunch(1, 40), lunch(2, 50), lunch(5, 60), lunch(6, 70), lunch(3, 100)]
        XCTAssertEqual(reference(meals), HabitualReference(carbs: 64, meals: 5, sameDayKind: false))
    }

    func testRoundingToTheNearestGram() {
        XCTAssertEqual(reference([lunch(1, 60), lunch(2, 61), lunch(5, 60), lunch(6, 61)])?.carbs, 61, "60,5 : 61")
        XCTAssertEqual(reference([lunch(1, 60), lunch(2, 60), lunch(5, 61)])?.carbs, 60, "60,33 : 60")
    }

    // MARK: Repas retenus

    func testMealsOutsideSixtyDaysFutureOtherMomentAndUnreadableAreExcluded() {
        let kept = [lunch(1, 40), lunch(2, 50), lunch(5, 60)]
        let ignored = [lunch(61, 500), lunch(-1, 500), lunch(6, 500, moment: .dinner), lunch(7, 0), lunch(8, .nan),
                       lunch(9, -20)]
        XCTAssertEqual(reference(kept + ignored), HabitualReference(carbs: 50, meals: 3, sameDayKind: false))
    }

    func testWindowIsExactlySixtyDays() {
        let edge = MealRecord(date: now.addingTimeInterval(-60 * 86400), carbs: 110, moment: .lunch)
        let before = MealRecord(date: now.addingTimeInterval(-60 * 86400 - 60), carbs: 110, moment: .lunch)
        XCTAssertEqual(reference([lunch(1, 40), lunch(2, 60), edge])?.carbs, 70)
        XCTAssertNil(reference([lunch(1, 40), lunch(2, 60), before]), "le repas hors fenêtre ne compte pas : 2 repas")
    }

    /// Un repas annoncé par « Je mange » (estimation, jamais une déclaration) n'entre pas dans la moyenne.
    func testAnnouncedMealsAreNotDeclaredMeals() {
        let announced = lunch(6, 500, id: GhostAnnouncedMeals.idPrefix + "1780000000")
        XCTAssertTrue(GhostAnnouncedMeals.isAnnounced(announced))
        XCTAssertEqual(reference([lunch(1, 40), lunch(2, 50), lunch(5, 60), announced])?.carbs, 50)
        XCTAssertNil(reference([lunch(1, 40), lunch(2, 50), announced]), "2 repas déclarés seulement")
    }

    func testUnderThreeDeclaredMealsThereIsNoReference() {
        XCTAssertNil(reference([]))
        XCTAssertNil(reference([lunch(1, 120)]))
        XCTAssertNil(reference([lunch(1, 120), lunch(2, 120)]))
        XCTAssertEqual(reference([lunch(1, 120), lunch(2, 120), lunch(5, 120)])?.meals, 3)
    }

    func testEntriesWithin45MinutesAreOneMeal() {
        let dessert = MealRecord(date: lunch(1, 0).date.addingTimeInterval(20 * 60), carbs: 20, moment: .lunch)
        // Repas de 60 g (40 + 20), 40 g et 40 g : 46,7 g, soit 47 g sur 3 repas.
        XCTAssertEqual(reference([lunch(1, 40), dessert, lunch(2, 40), lunch(5, 40)]),
                       HabitualReference(carbs: 47, meals: 3, sameDayKind: false))
    }

    func testBreakfastsAreCleanedLikeTheHabits() {
        func breakfast(_ days: Int, _ hour: Int, _ minute: Int, _ carbs: Double) -> MealRecord {
            MealRecord(date: date(2026, 6, 10, hour, minute).addingTimeInterval(-Double(days) * 86400), carbs: carbs,
                       moment: .breakfast)
        }
        // 8 h 00 et 8 h 30 le même jour : un seul repas de 50 g. Le « petit-déjeuner » de 13 h est mal étiqueté.
        let meals = [breakfast(1, 8, 0, 30), breakfast(1, 8, 30, 20), breakfast(2, 8, 0, 40), breakfast(5, 8, 0, 60),
                     breakfast(6, 13, 0, 300)]
        XCTAssertEqual(HabitualReference.of(.breakfast, meals: meals, now: now, timeZone: zone),
                       HabitualReference(carbs: 50, meals: 3, sameDayKind: false))
    }

    // MARK: Quantité proposée à la sélection

    private func offer(_ meals: [MealRecord], low: Double = 34.6, size: Double = 1, now: Date? = nil) -> HabitualMealOffer? {
        var settings = AnnouncedMealSettings.default
        settings.size[.usual] = size
        return HabitualReference.offer(reference: AnnouncedMealReference(moment: .lunch, carbs: low), meals: meals,
                                       settings: settings, now: now ?? self.now, timeZone: zone)
    }

    func testOfferShowsTheMeanOfDeclaredMeals() {
        XCTAssertEqual(offer(weekdayLunches), HabitualMealOffer(
            moment: .lunch, grams: 61, habitCarbs: 34.6, fromDeclaredMeals: true,
            detail: "Moyenne de 5 repas déclarés sur les 60 derniers jours (déjeuner, jours de semaine)."))
    }

    func testOfferSaysWhichDaysWereAveraged() {
        let fallback = offer([lunch(1, 40), lunch(2, 50), lunch(3, 60)])
        XCTAssertEqual(fallback?.detail, "Moyenne de 3 repas déclarés sur les 60 derniers jours (déjeuner, tous les jours confondus).")
        let saturday = date(2026, 6, 6, 11, 0)
        let weekend = [(5, 31), (5, 30), (5, 25), (5, 24), (5, 23)].map {
            MealRecord(date: date(2026, $0.0, $0.1, 12, 30), carbs: 90, moment: .lunch)
        }
        XCTAssertEqual(offer(weekend, now: saturday)?.detail,
                       "Moyenne de 5 repas déclarés sur les 60 derniers jours (déjeuner, week-ends et jours fériés).")
    }

    func testOfferAppliesTheSizeSettingAndSaysSo() {
        // 61 g × 1,2 = 73,2 : 73 g.
        XCTAssertEqual(offer(weekdayLunches, size: 1.2), HabitualMealOffer(
            moment: .lunch, grams: 73, habitCarbs: 34.6 * 1.2, fromDeclaredMeals: true,
            detail: "Moyenne de 5 repas déclarés sur les 60 derniers jours (déjeuner, jours de semaine) : 61 g. "
                + "Ta taille réglée pour le repas habituel (×1,2) donne 73 g."))
    }

    /// Sans assez de repas déclarés, la quantité reste l'estimation basse des habitudes, comme avant la V106.
    func testOfferFallsBackToTheLowEstimate() {
        XCTAssertEqual(offer([lunch(1, 120), lunch(2, 120)]), HabitualMealOffer(
            moment: .lunch, grams: 35, habitCarbs: 34.6, fromDeclaredMeals: false,
            detail: "Moins de 3 repas déclarés sur les 60 derniers jours (déjeuner) : c'est l'estimation basse de tes habitudes, comme avant."))
        // 34,6 g × 1,2 = 41,5 : 42 g.
        XCTAssertEqual(offer([], size: 1.2), HabitualMealOffer(
            moment: .lunch, grams: 42, habitCarbs: 34.6 * 1.2, fromDeclaredMeals: false,
            detail: "Moins de 3 repas déclarés sur les 60 derniers jours (déjeuner) : c'est l'estimation basse de tes habitudes, comme avant. "
                + "Ta taille réglée pour le repas habituel (×1,2) est comprise."))
    }

    func testOfferIsBoundedAndNeverInvented() {
        let large = offer([], low: 300)
        XCTAssertEqual(large?.grams, 250)
        XCTAssertEqual(large?.detail.hasSuffix(" La quantité est limitée à 250 g."), true)
        XCTAssertNil(offer([], low: 0.2), "moins de 1 g : rien à proposer")
        XCTAssertNil(offer([], low: .nan))
        XCTAssertNil(offer([], low: -5))
        // Taille illisible ou hors bornes : ramenée comme dans `AnnouncedMealSettings.clamped` (1, puis 0,1 à 2).
        XCTAssertEqual(offer(weekdayLunches, size: .nan)?.grams, 61)
        XCTAssertEqual(offer(weekdayLunches, size: 5)?.grams, 122)
    }

    /// Règle 2 du lot : la quantité saisie pour le repas du jour ne remplace pas la référence. À la sélection
    /// suivante, la même moyenne s'affiche, même si ce « Je mange » figure dans les repas connus du moteur.
    func testTheQuantityOfTheDayDoesNotChangeTheNextReference() {
        let first = offer(weekdayLunches)
        XCTAssertEqual(first?.grams, 61)
        // Le repas du jour est pris à 95 g : il n'existe que comme repas annoncé (« jemange- »).
        let chosen = HabitualReference.entered(95)
        XCTAssertEqual(chosen, 95)
        let today = MealRecord(date: now, carbs: 95, moment: .lunch, id: GhostAnnouncedMeals.idPrefix + "1781082000")
        let next = offer(weekdayLunches + [today], now: now.addingTimeInterval(86400))
        XCTAssertEqual(next?.grams, 61)
        // Seul un repas réellement déclaré dans Gluciprote déplace la moyenne : (303 + 95) / 6 = 66,3.
        let declared = MealRecord(date: now, carbs: 95, moment: .lunch, id: "repas-declare")
        XCTAssertEqual(offer(weekdayLunches + [declared], now: now.addingTimeInterval(86400))?.grams, 66)
    }

    func testEnteredQuantityBounds() {
        XCTAssertEqual(HabitualReference.entered(1), 1)
        XCTAssertEqual(HabitualReference.entered(80.4), 80)
        XCTAssertEqual(HabitualReference.entered(250), 250)
        XCTAssertNil(HabitualReference.entered(0))
        XCTAssertNil(HabitualReference.entered(251))
        XCTAssertNil(HabitualReference.entered(.nan))
        XCTAssertNil(HabitualReference.entered(.infinity))
    }

    // MARK: Dose du repas du jour

    private func plan(reference: AnnouncedMealReference, settings: AnnouncedMealSettings,
                      recommendation: Double? = 20) -> AnnouncedMealPlan {
        AnnouncedMeal.plan(type: .usual, reference: reference, settings: settings, carbRatio: 10, sensitivity: 40,
                           glucose: 110, glucoseDate: now.addingTimeInterval(-60), insulinOnBoard: 0,
                           loopRecommendation: recommendation, now: now, target: 110)
    }

    /// La quantité affichée est celle du plan : la taille réglée n'est pas appliquée une seconde fois.
    func testPlanUsesExactlyTheChosenQuantity() throws {
        var settings = AnnouncedMealSettings.default
        settings.size[.usual] = 1.2
        let inputs = try XCTUnwrap(HabitualReference.planInputs(moment: .lunch, chosenGrams: 73, settings: settings))
        XCTAssertEqual(inputs.reference, AnnouncedMealReference(moment: .lunch, carbs: 73))
        XCTAssertEqual(inputs.settings.size[.usual], 1)
        // Les autres types et toutes les parts gardent leurs réglages.
        XCTAssertEqual(inputs.settings.share, settings.share)
        for type in AnnouncedMealType.allCases where type != .usual {
            XCTAssertEqual(inputs.settings.size[type], settings.size[type])
        }
        let result = plan(reference: inputs.reference, settings: inputs.settings)
        XCTAssertEqual(result.carbs, 73)
        XCTAssertEqual(result.totalUnits, 7.3, accuracy: 0.0001)
        XCTAssertEqual(result.moment, .lunch)
    }

    func testPlanInputsRefuseAnUnreadableQuantity() {
        XCTAssertNil(HabitualReference.planInputs(moment: .lunch, chosenGrams: 0, settings: .default))
        XCTAssertNil(HabitualReference.planInputs(moment: .lunch, chosenGrams: 251, settings: .default))
        XCTAssertNil(HabitualReference.planInputs(moment: .lunch, chosenGrams: .nan, settings: .default))
    }

    /// La dose du jour suit la quantité saisie ce jour-là, avec les mêmes plafonds qu'avant (recommandation de Loop).
    func testDoseFollowsTheQuantityOfTheDay() throws {
        let small = try XCTUnwrap(HabitualReference.planInputs(moment: .lunch, chosenGrams: 40, settings: .default))
        let large = try XCTUnwrap(HabitualReference.planInputs(moment: .lunch, chosenGrams: 80, settings: .default))
        XCTAssertEqual(plan(reference: small.reference, settings: small.settings).totalUnits, 4, accuracy: 0.0001)
        XCTAssertEqual(plan(reference: large.reference, settings: large.settings).totalUnits, 8, accuracy: 0.0001)
        XCTAssertEqual(plan(reference: large.reference, settings: large.settings, recommendation: 5).totalUnits, 5,
                       accuracy: 0.0001, "la recommandation de Loop plafonne toujours la dose")
        XCTAssertEqual(plan(reference: large.reference, settings: large.settings, recommendation: nil).totalUnits, 0,
                       "recommandation absente : aucune dose, comme avant")
    }

    /// Mêmes entrées, mêmes sorties : sans repas déclaré et sans modification, le plan est celui de la V105
    /// (estimation basse multipliée par la taille), au gramme près pour les glucides.
    func testWithoutDeclaredMealThePlanIsTheOneOfV105() throws {
        for size in [1.0, 1.2, 0.5] {
            var settings = AnnouncedMealSettings.default
            settings.size[.usual] = size
            let low = AnnouncedMealReference(moment: .lunch, carbs: 35)
            let before = plan(reference: low, settings: settings)
            let shown = try XCTUnwrap(HabitualReference.offer(reference: low, meals: [], settings: settings, now: now,
                                                              timeZone: zone))
            XCTAssertFalse(shown.fromDeclaredMeals)
            let inputs = try XCTUnwrap(HabitualReference.planInputs(moment: shown.moment, chosenGrams: shown.grams,
                                                                    settings: settings))
            let after = plan(reference: inputs.reference, settings: inputs.settings)
            XCTAssertEqual(after.carbs, before.carbs, accuracy: 0.5)
            XCTAssertEqual(after.totalUnits, before.totalUnits, accuracy: 0.051)
            XCTAssertEqual(after.firstUnits, after.totalUnits)
            XCTAssertEqual(after.type, before.type)
            XCTAssertEqual(after.moment, before.moment)
            XCTAssertEqual(after.faceIDReasons, before.faceIDReasons)
        }
    }

    // MARK: Dose automatique inchangée

    /// Sécurité (règle 4 du lot) : la moyenne n'entre pas dans les habitudes. L'estimation basse qui sert à la dose
    /// automatique d'un repas non déclaré, et le verrou des 30 repas connus, restent ceux de `MealHabits`.
    func testAutomaticLowEstimateIsUnchangedAndDiffersFromTheReference() {
        let meals = (1...40).map { lunch($0, $0 % 3 == 0 ? 30 : 80) }
        let habits = MealHabits.habits(meals: meals, glucose: [], now: now, timeZone: zone)
        let habit = habits.first { $0.moment == .lunch && $0.dayKind == .workday }
        // 25e centile pondéré (un repas sur trois à 30 g) : 30 g, sous la borne de 80 / 2 = 40.
        XCTAssertEqual(habit?.estimatedCarbs, 30)
        XCTAssertEqual(habit?.insufficientHistory, false)
        XCTAssertGreaterThan(reference(meals)!.carbs, 60)
        // Le repère de « Je mange » pour les autres usages reste l'estimation basse.
        XCTAssertEqual(AnnouncedMeal.reference(type: .usual, habits: habits, now: now, timeZone: zone)?.carbs, 30)
        XCTAssertEqual(AnnouncedMeal.reference(type: .restaurant, habits: habits, now: now, timeZone: zone)?.carbs, 30)
        let few = MealHabits.habits(meals: Array(meals.prefix(29)), glucose: [], now: now, timeZone: zone)
        XCTAssertEqual(few.first?.insufficientHistory, true)
    }

    // MARK: Historique des habitudes inchangé

    /// « Je mange, repas habituel » d'il y a `days` jours à 12 h 30, première dose envoyée.
    private func announced(_ days: Int, carbs: Double, habitCarbs: Double?) -> AnnouncedMealEntry {
        AnnouncedMealEntry(date: lunch(days, 0).date, type: .usual, carbs: carbs, totalUnits: carbs / 10,
                           proposedFirst: carbs / 10, sentFirst: carbs / 10, habitCarbs: habitCarbs)
    }

    /// 30 déjeuners déclarés les jours pairs (un sur trois à 30 g, les autres à 80 g).
    private var declaredLunches: [MealRecord] { (1...30).map { lunch($0 * 2, $0 % 3 == 0 ? 30 : 80, id: "repas-\($0)") } }

    private func habits(_ entries: [AnnouncedMealEntry]) -> [MealHabit] {
        MealHabits.habits(meals: GhostAnnouncedMeals.merge(declaredLunches, announced: entries, timeZone: zone), glucose: [],
                          now: now, timeZone: zone)
    }

    private func lunchEstimate(_ habits: [MealHabit]) -> Double? {
        habits.first { $0.moment == .lunch && $0.dayKind == .workday }?.estimatedCarbs
    }

    /// La quantité proposée garde, à part, les glucides que la V105 inscrivait pour ce « Je mange » : l'estimation
    /// basse multipliée par la taille réglée, même formule que le plan.
    func testOfferKeepsTheQuantityOfV105ForTheHabits() throws {
        var settings = AnnouncedMealSettings.default
        settings.size[.usual] = 1.2
        let low = AnnouncedMealReference(moment: .lunch, carbs: 34.6)
        let shown = try XCTUnwrap(offer(weekdayLunches, size: 1.2))
        XCTAssertEqual(shown.grams, 73)
        XCTAssertEqual(shown.habitCarbs, plan(reference: low, settings: settings).carbs)
        XCTAssertEqual(offer(weekdayLunches)?.habitCarbs, 34.6)
        XCTAssertEqual(offer([])?.habitCarbs, 34.6)
        // Estimation basse illisible alors qu'une moyenne existe : 0, jamais une valeur non finie dans le journal.
        XCTAssertEqual(offer(weekdayLunches, low: .nan)?.habitCarbs, 0)
        XCTAssertEqual(offer(weekdayLunches, low: .infinity)?.habitCarbs, 0)
        XCTAssertEqual(offer(weekdayLunches, low: -4)?.habitCarbs, 0)
    }

    /// Le repas annoncé garde ses deux quantités : la réelle (celle de la dose, lue par le modèle et les détecteurs)
    /// et celle des habitudes.
    func testAnnouncedRecordKeepsBothQuantities() {
        let v106 = GhostAnnouncedMeals.records(announced: [announced(1, carbs: 95, habitCarbs: 34.6)], existing: [],
                                               timeZone: zone)
        XCTAssertEqual(v106.count, 1)
        XCTAssertEqual(v106.first?.carbs, 95)
        XCTAssertEqual(v106.first?.habitCarbs, 34.6)
        XCTAssertEqual(v106.first?.moment, .lunch)
        XCTAssertEqual(v106.first.map(GhostAnnouncedMeals.isAnnounced), true)
        // Annonce d'avant la V106, ou d'un autre type : rien ne change.
        let v105 = GhostAnnouncedMeals.records(announced: [announced(1, carbs: 34.6, habitCarbs: nil)], existing: [],
                                               timeZone: zone)
        XCTAssertEqual(v105, [MealRecord(date: lunch(1, 0).date, carbs: 34.6, moment: .lunch, id: v106.first?.id)])
        XCTAssertNil(v105.first?.habitCarbs)
    }

    /// Sécurité (règle 4 du lot) : mêmes entrées, mêmes sorties. Les habitudes, donc l'estimation basse qui sert à
    /// la dose automatique d'un repas non déclaré, sont celles que la V105 calculait, quelle que soit la quantité
    /// retenue sur l'écran du repas habituel (61 g, 150 g ou 250 g au lieu de 30 g).
    func testHabitsAreTheOnesOfV105WhateverTheQuantityOfTheDay() {
        let days = Array(stride(from: 1, through: 39, by: 2))
        let before = habits(days.map { announced($0, carbs: 30, habitCarbs: nil) })
        XCTAssertEqual(lunchEstimate(before), 30)
        for chosen in [61.0, 150, 250] {
            let after = habits(days.map { announced($0, carbs: chosen, habitCarbs: 30) })
            XCTAssertEqual(after, before, "quantité du jour : \(chosen) g")
        }
        // Ce que ce champ empêche : sans lui, la quantité du jour remonterait l'estimation basse.
        let leaking = habits(days.map { announced($0, carbs: 150, habitCarbs: nil) })
        XCTAssertGreaterThan(lunchEstimate(leaking) ?? 0, 30)
    }

    /// Une quantité d'habitude nulle ou illisible n'alimente pas les habitudes (comme un repas de 0 g avant la V106).
    func testUnreadableHabitQuantityFeedsNothing() {
        let alone = MealHabits.habits(meals: declaredLunches, glucose: [], now: now, timeZone: zone)
        for value in [0.0, -3, .nan, .infinity] {
            let record = MealRecord(date: lunch(1, 0).date, carbs: 95, moment: .lunch, id: "jemange-1", habitCarbs: value)
            XCTAssertEqual(MealHabits.habits(meals: declaredLunches + [record], glucose: [], now: now, timeZone: zone), alone)
        }
    }

    /// Les repas sans ce champ sont comptés comme avant, et les fichiers s'écrivent comme avant.
    func testRecordsWithoutTheFieldAreUnchanged() throws {
        let record = MealRecord(date: now, carbs: 35, moment: .lunch, id: "repas-1")
        XCTAssertNil(record.habitCarbs)
        XCTAssertEqual(record.forHabits, record)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(record), as: UTF8.self).contains("habitCarbs"))
        let entry = AnnouncedMealEntry(date: now, type: .usual, carbs: 35, totalUnits: 3.5, proposedFirst: 3.5, sentFirst: 3.5)
        XCTAssertNil(entry.habitCarbs)
        let data = try JSONEncoder().encode(entry)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("habitCarbs"))
        XCTAssertEqual(try JSONDecoder().decode(AnnouncedMealEntry.self, from: data), entry)
        // Avec le champ : relu à l'identique.
        let kept = announced(1, carbs: 95, habitCarbs: 34.6)
        XCTAssertEqual(try JSONDecoder().decode(AnnouncedMealEntry.self, from: JSONEncoder().encode(kept)), kept)
        let both = MealRecord(date: now, carbs: 95, moment: .lunch, id: "jemange-1", habitCarbs: 34.6)
        XCTAssertEqual(both.forHabits.carbs, 34.6)
        XCTAssertEqual(try JSONDecoder().decode(MealRecord.self, from: JSONEncoder().encode(both)), both)
    }
}
