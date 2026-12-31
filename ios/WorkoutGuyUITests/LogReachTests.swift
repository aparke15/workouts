import XCTest

/// Log set stays on screen when a workout opens, whatever sits above it.
@MainActor
final class LogReachTests: XCTestCase {
    private let app = XCUIApplication()
    private let scope = UUID().uuidString

    override func setUp() async throws { continueAfterFailure = false }

    override func tearDown() async throws { XCUIDevice.shared.orientation = .portrait }

    private func launch(_ size: String = "L", flags: [String] = []) {
        app.terminate()
        app.launchEnvironment["WORKOUT_TEST_ID"] = scope
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory" + size] + flags
        app.launch()
        XCTAssertTrue(app.staticTexts["home.title"].waitForExistence(timeout: 10))
    }

    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 6), id, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 5), id, line: line)
        button.tap()
    }

    private func see(_ label: String, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[label].firstMatch.waitForExistence(timeout: 6), label, line: line)
    }

    /// Closes the keyboard after each field, which can otherwise cover the next one.
    private func enter(_ id: String, _ text: String, line: UInt = #line) {
        let field = app.textFields[id]
        XCTAssertTrue(field.waitForExistence(timeout: 6), id, line: line)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), id, line: line)
        field.typeText(text)
        tap("Done")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), id, line: line)
    }

    /// Scrolls until the whole element is above the pinned button. Behind that button an element still
    /// counts as hittable, and a tap on it would log the set.
    private func scrollClear(_ element: XCUIElement) {
        let log = app.buttons["workout.log"]
        for _ in 0..<12 where !element.exists || !element.isHittable || (log.exists && element.frame.maxY > log.frame.minY) {
            app.swipeUp(velocity: .slow)
        }
    }

    private func startTemplate(_ id: String, gear: String = "No Equipment") {
        tap("workout.oneOff")
        tap("templates.workouts")
        tap("templates.gear")
        tap(gear)
        let row = app.buttons["templates.pick.\(id)"]
        for _ in 0..<6 where !row.exists || !row.isHittable { app.swipeUp(velocity: .slow) }
        tap("templates.pick.\(id)")
        tap("templates.use")
        XCTAssertTrue(app.buttons["workout.log"].waitForExistence(timeout: 8))
    }

    /// The whole button is on screen, above the home indicator or an open keyboard.
    private func checkLog(_ context: String, line: UInt = #line) {
        let log = app.buttons["workout.log"]
        XCTAssertTrue(log.waitForExistence(timeout: 6), context, line: line)
        XCTAssertTrue(log.wait(for: \.isHittable, toEqual: true, timeout: 4), context, line: line)
        XCTAssertEqual(app.buttons.matching(identifier: "workout.log").count, 1, context, line: line)
        let keyboard = app.keyboards.firstMatch
        let bottom = keyboard.exists ? keyboard.frame.minY : app.frame.maxY
        XCTAssertGreaterThanOrEqual(log.frame.minY, 0, "\(context) \(log.frame)", line: line)
        XCTAssertLessThanOrEqual(log.frame.maxY, bottom, "\(context) \(log.frame)", line: line)
        XCTAssertGreaterThanOrEqual(log.frame.height, 44, context, line: line)
    }

    func testSupersetWithNotesAtLargeText() {
        launch()
        startTemplate("hotel-room")
        checkLog("Default size")
        for size in ["AccessibilityL", "AccessibilityXXXL"] {
            launch(size)
            XCTAssertTrue(app.buttons["workout.dayNotes"].exists)
            checkLog(size)
        }
        // The same button logs each half of the superset, then starts the rest.
        tap("workout.log")
        see("1 of 16 sets logged")
        checkLog("Second exercise")
        tap("workout.log")
        see("2 of 16 sets logged")
        checkLog("Resting")
    }

    func testDraftKeyboardAndDropSetAtLargeText() {
        launch()
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        enter("Exercise name", "Press")
        enter("Starting weight", "20")
        // The form creates this row only once it scrolls into view.
        let save = app.buttons["Save exercise"]
        for _ in 0..<4 where !save.exists || !save.isHittable { app.swipeUp(velocity: .slow) }
        tap("Save exercise")
        checkLog("Default size")
        launch("AccessibilityXXXL")
        checkLog("Weighted set")

        // The pinned button saves the fields, even once they scroll away.
        let weight = app.textFields["actual.weight"]
        scrollClear(weight)
        weight.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        weight.typeText("42.5")
        checkLog("Keyboard open")
        XCTAssertFalse(weight.frame.intersects(app.buttons["workout.log"].frame))
        tap("Done")
        for _ in 0..<8 where !app.staticTexts["home.title"].isHittable { app.swipeDown() }
        checkLog("Scrolled to the top")
        tap("workout.log")
        see("1 of 3 sets logged")
        for count in 2...3 {
            tap("workout.log")
            see("\(count) of 3 sets logged")
        }
        XCTAssertTrue(app.buttons["Finish workout"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["workout.log"].exists)

        let drop = app.buttons["Add drop set · Press"]
        for _ in 0..<6 where !drop.exists || !drop.isHittable { app.swipeUp(velocity: .slow) }
        drop.tap()
        checkLog("Drop set")
        let logged = app.staticTexts["42.5 lb × 12 logged"].firstMatch
        let order = app.buttons["workout.order"]
        scrollClear(order)
        order.tap()
        for _ in 0..<6 where !logged.exists { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(logged.exists)
    }

    func testTimedSetAtLargeText() {
        launch()
        startTemplate("desk-reset")
        launch("AccessibilityXXXL", flags: ["-testSetClock"])
        checkLog("Timed set")
        let start = app.buttons["Start timer"]
        scrollClear(start)
        start.tap()
        XCTAssertTrue(app.buttons["Stop timer"].waitForExistence(timeout: 5))
        checkLog("Timer running")
        tap("workout.log")
        checkLog("Next timed set")
    }

    func testShortScreenPinsAtDefaultSize() {
        launch()
        startTemplate("hotel-room")
        let skip = app.buttons["workout.skip"]
        let inline = app.buttons["workout.log"].frame
        if app.frame.height > 800 {
            XCTAssertEqual(inline.midY, skip.frame.midY, accuracy: 1, "A tall screen keeps Log beside Skip")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.wait(for: \.frame.isLandscape, toEqual: true, timeout: 5))
        checkLog("Landscape")
    }
}

private extension CGRect {
    var isLandscape: Bool { width > height }
}
