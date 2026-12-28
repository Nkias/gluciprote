import XCTest
@testable import GlucoprotKit

final class MealReminderPolicyTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Paris")!
        return c
    }
    private func time(_ hour: Int, _ minute: Int, day: Int = 25) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    func testProposedTimesUseExpectedMealNotTheTimeOfTheTap() {
        let options = MealReminderPolicy.options(meal: time(12, 30), now: time(12, 0), calendar: calendar)
        XCTAssertEqual(options.map(\.delay), [15,30,45,60])
        XCTAssertEqual(options.map(\.time), [time(12,45), time(13,0), time(13,15), time(13,30)])
    }
    func testCustomAndRepeatedDelay() {
        let target = MealReminderPolicy.target(13*60+17, after: time(12,30), now: time(12,3), calendar: calendar)
        XCTAssertEqual(target, time(13,17))
        XCTAssertEqual(MealReminderPolicy.options(meal: time(13,17), now: time(13,2), calendar: calendar).first?.time, time(13,32))
    }
    func testNoNextDayOrPast() {
        XCTAssertEqual(MealReminderPolicy.options(meal: time(23, 30), now: time(23, 0), calendar: calendar).map(\.delay), [15])
        XCTAssertTrue(MealReminderPolicy.options(meal: time(23, 50), now: time(23, 30), calendar: calendar).isEmpty)
        for t in [-1,0,750,751,1440,1900] {
            XCTAssertNil(MealReminderPolicy.target(t, after: time(12,30), now: time(12,31), calendar: calendar))
        }
    }
    func testOneReminderEightMinutesAfterTheFirst() {
        let times = MealReminderPolicy.dates(meal: time(12,30), now: time(10,0), deferred: false)
        XCTAssertEqual(times,[time(12,0),time(12,8)])
    }
    func testNoStandaloneFollowUp() {
        XCTAssertTrue(MealReminderPolicy.dates(meal: time(12,30), now: time(12,3), deferred: false).isEmpty)
        XCTAssertEqual(MealReminderPolicy.dates(meal: time(12,30), now: time(12,21), deferred: true).count, 1)
    }
    func testStaleResponseCannotTargetAnotherMeal() {
        let meal = time(12,30)
        XCTAssertTrue(MealReminderPolicy.valid(meal, current: meal, now: time(12,2), calendar: calendar))
        for proposed in [nil, time(12,45), time(12,30,day:26)] {
            XCTAssertFalse(MealReminderPolicy.valid(meal, current: proposed, now: time(12,2), calendar: calendar))
        }
        XCTAssertFalse(MealReminderPolicy.valid(meal, current: meal, now: time(13,15), calendar: calendar))
        XCTAssertNotEqual(MealReminderPolicy.key("a",meal: meal),MealReminderPolicy.key("a",meal: time(12,45)))
    }

    // MARK: - V106, lot K : vérification d'un report, affichage sur écran verrouillé compris

    private let noticeKey = "cle-du-repas"
    private let firstID = "anticipation.cle-du-repas"
    private let fallbackID = "heure-du-repas.cle-du-repas"
    private let shown = MealReminderPolicy.Display(authorized: true, lockScreen: true)

    private func pending(_ identifier: String, _ date: Date?, key: String? = "cle-du-repas") -> PendingReminder {
        PendingReminder(identifier: identifier, noticeKey: key, next: date)
    }

    private func warning(target: Date, now: Date, display: MealReminderPolicy.Display? = nil,
                         _ reminders: [PendingReminder]) -> String? {
        MealReminderPolicy.reportWarning(target: target, now: now, display: display ?? shown, key: noticeKey,
                                         first: firstID, fallback: fallbackID, pending: reminders)
    }

    /// Report à 13 h décidé à 12 h : rappel anticipé à 12 h 30, relance à 12 h 38, rappel à l'heure du repas.
    private var farReminders: [PendingReminder] {
        [pending(firstID, time(12, 30)), pending(firstID + ".again", time(12, 38)), pending(fallbackID, time(13, 0))]
    }

    func testDeferredReminderIsConfirmedWhenEveryReminderIsScheduledAndTheLockedScreenShowsIt() {
        XCTAssertNil(warning(target: time(13, 0), now: time(12, 0), farReminders))
    }

    /// Sans affichage sur l'écran verrouillé, le report n'est jamais annoncé comme confirmé, même si tous les
    /// rappels sont programmés : c'est le premier avertissement donné.
    func testLockedScreenDisplayOffIsReportedBeforeAnythingElse() {
        let text = "Affichage sur écran verrouillé non confirmé. Vérifie les réglages de notification."
        for display in [MealReminderPolicy.Display(authorized: true, lockScreen: false),
                        MealReminderPolicy.Display(authorized: false, lockScreen: true),
                        MealReminderPolicy.Display(authorized: false, lockScreen: false)] {
            XCTAssertEqual(warning(target: time(13, 0), now: time(12, 0), display: display, farReminders), text)
            XCTAssertEqual(warning(target: time(13, 0), now: time(12, 0), display: display, []), text)
        }
    }

    func testEachMissingReminderIsNamed() {
        let target = time(13, 0), now = time(12, 0)
        XCTAssertEqual(warning(target: target, now: now, farReminders.filter { $0.identifier != fallbackID }),
                       "Rappel à l’heure du repas non confirmé.")
        XCTAssertEqual(warning(target: target, now: now, farReminders.filter { $0.identifier != firstID }),
                       "Rappel anticipé non confirmé.")
        XCTAssertEqual(warning(target: target, now: now, farReminders.filter { $0.identifier != firstID + ".again" }),
                       "Relance après huit minutes non confirmée.")
        XCTAssertEqual(warning(target: target, now: now, []), "Rappel à l’heure du repas non confirmé.")
    }

    func testReportToATimeAlreadyReachedIsReported() {
        XCTAssertEqual(warning(target: time(13, 0), now: time(13, 0), farReminders),
                       "L’heure prévue est déjà atteinte. Vérifie le calendrier.")
        XCTAssertEqual(warning(target: time(13, 0), now: time(13, 5), farReminders),
                       "L’heure prévue est déjà atteinte. Vérifie le calendrier.")
    }

    /// Report rapproché : l'heure du rappel anticipé est déjà passée. Il faut alors un rappel avant le repas, sauf
    /// à moins d'une minute du repas.
    func testCloseDeferralNeedsOneReminderBeforeTheMeal() {
        let target = time(13, 0), now = time(12, 40)
        let close = [pending(firstID, time(12, 55)), pending(fallbackID, target)]
        XCTAssertNil(warning(target: target, now: now, close))
        XCTAssertEqual(warning(target: target, now: now, [pending(fallbackID, target)]), "Rappel rapproché non confirmé.")
        // Un rappel « rapproché » programmé à l'heure du repas n'en est pas un.
        XCTAssertEqual(warning(target: target, now: now, [pending(firstID, target), pending(fallbackID, target)]),
                       "Rappel rapproché non confirmé.")
        let lastMinute = target.addingTimeInterval(-45)
        XCTAssertNil(warning(target: target, now: lastMinute, [pending(fallbackID, target)]))
    }

    /// Un rappel d'un autre repas, à une autre heure, déjà passé ou sans date ne confirme rien.
    func testStaleMistimedOrUndatedReminderDoesNotCount() {
        let target = time(13, 0), now = time(12, 0)
        func replacing(_ identifier: String, by reminder: PendingReminder) -> [PendingReminder] {
            farReminders.filter { $0.identifier != identifier } + [reminder]
        }
        XCTAssertEqual(warning(target: target, now: now, replacing(fallbackID, by: pending(fallbackID, target, key: "autre-repas"))),
                       "Rappel à l’heure du repas non confirmé.")
        XCTAssertEqual(warning(target: target, now: now, replacing(fallbackID, by: pending(fallbackID, target, key: nil))),
                       "Rappel à l’heure du repas non confirmé.")
        XCTAssertEqual(warning(target: target, now: now, replacing(fallbackID, by: pending(fallbackID, nil))),
                       "Rappel à l’heure du repas non confirmé.")
        XCTAssertEqual(warning(target: target, now: now, replacing(fallbackID, by: pending(fallbackID, time(13, 1)))),
                       "Rappel à l’heure du repas non confirmé.")
        XCTAssertEqual(warning(target: target, now: now, replacing(firstID, by: pending(firstID, time(12, 31)))),
                       "Rappel anticipé non confirmé.")
        XCTAssertEqual(warning(target: target, now: now, replacing(firstID, by: pending(firstID, time(11, 59)))),
                       "Rappel anticipé non confirmé.")
        // Tolérance d'une seconde sur l'heure programmée.
        XCTAssertNil(warning(target: target, now: now,
                             replacing(firstID, by: pending(firstID, time(12, 30).addingTimeInterval(0.5)))))
    }

    /// Ce que le planificateur programme (`dates`) est exactement ce que la vérification attend : les deux règles
    /// ne peuvent pas diverger sans que cet essai échoue.
    func testWhatTheSchedulerPlansSatisfiesTheVerification() {
        let target = time(13, 0)
        for now in [time(9, 0), time(12, 0), time(12, 29), time(12, 31), time(12, 40), time(12, 58)] {
            let dates = MealReminderPolicy.dates(meal: target, now: now, deferred: true)
            var reminders = [pending(fallbackID, target)]
            if let first = dates.first { reminders.append(pending(firstID, first)) }
            if dates.count == 2 { reminders.append(pending(firstID + ".again", dates[1])) }
            XCTAssertNil(warning(target: target, now: now, reminders), "report décidé à \(now)")
        }
    }
}
