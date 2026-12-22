import XCTest

/// fork: uses our screens with made-up data the way the owner does (EXTRAS_PATCHES.md). Every step leaves a
/// screenshot in the test result. It never signs in anywhere, and nothing is sent.
@MainActor
final class LogTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws { continueAfterFailure = false }

    func testDoseIsOneTapAndCanBeUndone() {
        launch()
        let dose = app.buttons["dose-Elvanse-morning"]
        XCTAssertTrue(dose.waitForExistence(timeout: 60))
        XCTAssertEqual(dose.value as? String, "Open")
        dose.tap()
        wait(dose, value: "Taken")
        shoot("dose-taken")
        dose.tap()
        shoot("dose-question")
        app.buttons["Delete"].firstMatch.tap()
        wait(dose, value: "Open")
    }

    func testWeightSymptomAndNoteShowUpOnTheDay() {
        launch()
        tap("log-weight")
        let kg = app.textFields["weight-kg"]
        XCTAssertTrue(kg.waitForExistence(timeout: 10))
        kg.typeText("81,4")
        XCTAssertTrue(app.datePickers.firstMatch.isHittable)       // not behind the keyboard
        shoot("weight")
        tap("log-save")
        tap("log-symptom")
        tap("severity-6")
        shoot("symptom")
        tap("log-save")
        tap("log-note")
        let note = app.descendants(matching: .any)["note-text"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        note.typeText("Slept badly")
        shoot("note")
        tap("log-save")
        for id in ["logged-weight", "logged-migraine", "logged-note"] { reveal(app.buttons[id].firstMatch) }
        shoot("also-logged")
        // Tapping a logged row changes it.
        app.buttons["logged-migraine"].firstMatch.tap()
        XCTAssertTrue(app.buttons["severity-6"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["severity-6"].isSelected)
        tap("severity-3")
        tap("log-save")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '3/10'")).firstMatch.waitForExistence(timeout: 10))
    }

    func testFoodFromTheTableAndFromAPhoto() {
        launch()
        tap("log-food")
        let search = app.textFields["search-field"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        shoot("add-food")
        search.tap()
        search.typeText("skyr")
        let plus = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'plus-search-food-'")).firstMatch
        XCTAssertTrue(plus.waitForExistence(timeout: 15))
        sleep(2)                                                   // the keyboard is still coming up
        plus.tap()
        XCTAssertTrue(app.descendants(matching: .any)["add-added"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.keyboards.firstMatch.exists)              // ready for the next food
        shoot("added")
        search.typeText("egg")
        let hit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search-food-'")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 15))
        XCTAssertTrue(hit.label.hasPrefix("Egg, 1 egg"), hit.label)       // the plain food first, not a battery hen
        shoot("search")
        hit.tap()
        let amount = app.textFields["amount-field"]
        XCTAssertTrue(amount.waitForExistence(timeout: 10))
        XCTAssertEqual(amount.value as? String, "1")
        amount.typeText("2")
        XCTAssertEqual(amount.value as? String, "2")               // replaced, not "12"
        shoot("amount")
        app.segmentedControls.buttons["Grams"].tap()
        XCTAssertEqual(amount.value as? String, "100")
        tap("amount-add")
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        tap("add-close")
        XCTAssertTrue(app.buttons["log-food"].waitForExistence(timeout: 10))
        let draft = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Chicken breast'")).firstMatch
        reveal(draft)
        shoot("meals")
        draft.tap()
        shoot("meal-check")
        tap("log-it")
        XCTAssertTrue(app.buttons["log-food"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Check it"].exists)
        shoot("meal-logged")
    }

    func testEarlierDayAndBack() {
        launch()
        tap("day-back")
        XCTAssertTrue(app.navigationBars["Yesterday"].waitForExistence(timeout: 10))
        shoot("yesterday")
        tap("day-today")
        XCTAssertTrue(app.navigationBars["Today"].waitForExistence(timeout: 10))
    }

    func testNOOPsOwnScreensOpenFromBody() {
        launch("--page", "body")
        for id in ["body-night", "body-workouts", "body-live"] {
            let row = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(app.navigationBars["Body"].waitForExistence(timeout: 60))
            reveal(row)
            row.tap()
            sleep(2)
            shoot(id)
            app.navigationBars.buttons.firstMatch.tap()
        }
        XCTAssertTrue(app.navigationBars["Body"].waitForExistence(timeout: 10))
    }

    func testStrapAndClassicNOOPAreReachable() {
        launch("--page", "settings")
        tap("settings-strap")
        sleep(2)
        shoot("devices")
        app.navigationBars.buttons.firstMatch.tap()
        let classic = app.buttons["open-classic"]
        reveal(classic)
        classic.tap()
        XCTAssertTrue(app.buttons["back-to-log"].waitForExistence(timeout: 20))
        sleep(3)
        shoot("classic")
        tap("back-to-log")
        XCTAssertTrue(app.tabBars.buttons["Body"].waitForExistence(timeout: 20))
    }

    func testLightAndDarkAreChosenInSettings() {
        launch("--page", "settings", appearance: nil)
        for (name, light) in [("Light", true), ("Dark", false)] {
            let choice = app.segmentedControls["appearance"].buttons[name]
            XCTAssertTrue(choice.waitForExistence(timeout: 60))
            choice.tap()
            sleep(1)
            XCTAssertEqual(brightness() > 0.5, light, name)
            shoot("settings-\(name.lowercased())")
        }
        launch("--page", "settings", appearance: nil)
        XCTAssertTrue(app.segmentedControls["appearance"].buttons["Dark"].waitForExistence(timeout: 60))
        XCTAssertTrue(app.segmentedControls["appearance"].buttons["Dark"].isSelected, "The choice is kept")
        app.segmentedControls["appearance"].buttons["System"].tap()
    }

    // MARK: helpers

    /// 0 is black, 1 is white: the whole screen drawn into one pixel.
    private func brightness() -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(app.screenshot().image.cgImage!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[0..<3].reduce(0) { $0 + Double($1) } / 765
    }

    /// `appearance: nil` leaves the choice to the app's own setting.
    private func launch(_ extra: String..., appearance: String? = "dark") {
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB", "--demo-seed", "--demo-food"]
            + (appearance.map { ["-theme.appearance", $0] } ?? []) + extra
        app.launch()
    }

    private func tap(_ id: String) {
        let e = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(e.waitForExistence(timeout: 60), id)
        e.tap()
    }

    /// Scrolls until it is clear of the log bar, which covers the lowest rows.
    private func reveal(_ e: XCUIElement) {
        for _ in 0..<6 {
            if e.exists, e.isHittable, e.frame.maxY < app.frame.height * 0.78 { return }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(e.exists && e.isHittable, "\(e) is not reachable")
    }

    private func wait(_ e: XCUIElement, value: String) {
        let done = expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: e)
        wait(for: [done], timeout: 10)
    }

    private func shoot(_ name: String) {
        sleep(1)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
