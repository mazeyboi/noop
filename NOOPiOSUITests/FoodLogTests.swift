import XCTest

/// fork: uses our food log with made-up meals the way its owner does (EXTRAS_PATCHES.md). Every step leaves a
/// screenshot in the test result. It never signs in anywhere.
final class FoodLogTests: XCTestCase {

    @MainActor
    func testCheckAndLogAMeal() {
        continueAfterFailure = false
        let app = launch()
        app.tabBars.buttons["Food"].firstMatch.tap()
        let photo = app.buttons["Photo of your meal"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 4)   // the gauge fills
        shoot(app, "1-food")

        let draft = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Chicken breast")).firstMatch
        if !draft.isHittable { app.swipeUp() }
        shoot(app, "2-list")
        draft.tap()
        let log = app.buttons["Log this meal"].firstMatch
        XCTAssertTrue(log.waitForExistence(timeout: 10))
        shoot(app, "3-check")
        app.buttons["1/2"].firstMatch.tap()
        let rice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Rice")).firstMatch
        if !rice.isHittable { app.swipeUp() }
        XCTAssertTrue(rice.label.contains("100 g"), rice.label)
        shoot(app, "4-half")
        rice.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 10))
        shoot(app, "5-change-food")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(log.waitForExistence(timeout: 10))
        log.tap()
        XCTAssertTrue(log.waitForNonExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        shoot(app, "6-logged")
        XCTAssertFalse(app.staticTexts["CHECK AND LOG"].exists)
    }

    @MainActor
    func testTheOtherPagesOpen() {
        continueAfterFailure = false
        for (row, title) in [("Medicine, weight & notes", "Medicine & notes"), ("Food settings", "Food settings")] {
            let app = launch()
            app.tabBars.buttons["Food"].firstMatch.tap()
            let button = app.buttons[row].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 30))
            for _ in 0..<4 where !button.isHittable { app.swipeUp() }
            button.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10))
            if title == "Food settings" { XCTAssertTrue(app.buttons["Continue with ChatGPT"].firstMatch.exists) }
            shoot(app, "7-\(title)")
            app.terminate()
        }
        let app = launch()
        app.tabBars.buttons["Food"].firstMatch.tap()
        let photo = app.buttons["Photo of your meal"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        photo.tap()
        XCTAssertTrue(app.navigationBars["Log food"].waitForExistence(timeout: 10))
        shoot(app, "8-log-food")
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB", "--demo-seed", "--demo-food",
                               "-noop.coachEnabled", "NO"]
        app.launch()
        return app
    }

    @MainActor
    private func shoot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
