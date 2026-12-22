import XCTest
@testable import GlucoprotKit

final class AppNavigationTests: XCTestCase {
    func test_barWithLoopAndTracking() {
        XCTAssertEqual(AppNavigation.barTabs(inLoop: true, showsLoop: true), [.meal, .loop, .dashboard, .day, .trio])
    }

    func test_barWithLoopWithoutTracking() {
        XCTAssertEqual(AppNavigation.barTabs(inLoop: true, showsLoop: false), [.meal, .loop, .dashboard, .day, .foods])
    }

    func test_barWithoutLoop() {
        XCTAssertEqual(AppNavigation.barTabs(inLoop: false), [.meal, .dashboard, .day, .foods, .trends])
    }

    func test_prepareNotInBar() {
        for inLoop in [true, false] {
            for showsLoop in [true, false] {
                XCTAssertFalse(AppNavigation.barTabs(inLoop: inLoop, showsLoop: showsLoop).contains(.prepare))
            }
        }
    }

    func test_mealSectionWithLoop() {
        XCTAssertEqual(mealItems(inLoop: true, showsLoop: true), [.prepare, .foods, .advice])
    }

    func test_mealSectionOthers() {
        XCTAssertEqual(mealItems(inLoop: true, showsLoop: false), [.prepare, .advice, .mealHistory])
        XCTAssertEqual(mealItems(inLoop: false, showsLoop: true), [.prepare, .advice, .mealHistory])
    }

    func test_prepareScreen() {
        XCTAssertEqual(MenuScreen.prepare.title, "Préparer")
        XCTAssertTrue(MenuScreen.prepare.detail.isEmpty)
        XCTAssertEqual(MenuScreen.prepare.symbol, "list.bullet.clipboard")
        XCTAssertEqual(MenuScreen.prepare.tab, .prepare)
    }

    func test_otherSections() {
        let sections = AppNavigation.menuSections(inLoop: true, showsLoop: true, careAgenda: false)
        XCTAssertEqual(sections.map(\.title), ["SUIVRE", "MANGER", "INSULINE", "RÉGLAGES"])
        XCTAssertEqual(sections[0].items, [.trends, .analysis, .simulator, .sensorDoubt])
        XCTAssertEqual(sections[2].items, [.insulinLog, .ghost, .mealHistory])
        XCTAssertEqual(sections[3].items, [.settings])
    }

    func test_openUsesLoopPresenter() {
        let navigation = AppNavigation()
        var requested: MenuScreen?
        navigation.onMenuScreenRequest = { requested = $0 }
        navigation.open(.prepare)
        XCTAssertEqual(requested, .prepare)
        XCTAssertNil(navigation.menuScreen)
    }

    func test_openWithoutPresenter() {
        let navigation = AppNavigation()
        navigation.open(.prepare)
        XCTAssertEqual(navigation.menuScreen, .prepare)
    }

    private func mealItems(inLoop: Bool, showsLoop: Bool) -> [MenuScreen] {
        AppNavigation.menuSections(inLoop: inLoop, showsLoop: showsLoop, careAgenda: false)
            .first { $0.title == "MANGER" }?.items ?? []
    }
}
