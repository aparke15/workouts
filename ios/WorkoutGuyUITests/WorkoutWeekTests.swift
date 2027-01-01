import XCTest

/// The Workout tab's first row: this week, and Log weight (#121).
@MainActor
final class WorkoutWeekTests: XCTestCase {
    private let fixture = ControlsFixture()
    private var app: XCUIApplication { fixture.app }

    private func launch(size: String? = nil) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"  // Friday 2027-01-15, 03:00 in New York
        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
        app.launchEnvironment["TZ"] = "America/New_York"
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
        app.launch()
    }

    func testWeekShowsTrainedDaysAndOpensTheCalendarOnToday() {
        continueAfterFailure = false
        fixture.open(.empty)
        for _ in 1...3 { fixture.tap("workout.log") }
        fixture.tap("Finish workout")
        let week = app.buttons["workout.week"]
        XCTAssertTrue(week.waitForExistence(timeout: 8))
        let counted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1 workout, Friday"), object: week)
        XCTAssertEqual(XCTWaiter.wait(for: [counted], timeout: 6), .completed, "\(week.value ?? "")")

        // The calendar keeps the day picked there, but the week always opens on today.
        fixture.tap("tab.calendar")
        fixture.tap("calendar.2027-1-2")
        fixture.tap("tab.workout")
        fixture.tap("tab.calendar")
        XCTAssertTrue(app.buttons["calendar.2027-1-2"].isSelected)
        fixture.tap("tab.workout")
        fixture.tap("workout.week")
        let today = app.buttons["calendar.2027-1-15"]
        XCTAssertTrue(today.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(app.buttons["tab.calendar"].isSelected)
        XCTAssertEqual(today.value as? String, "1 workout")
    }

    func testLogWeightOpensTheFormAndProgressHasTheEntry() {
        launch()
        // Progress reads its own copy first, so the new entry has to reach it.
        fixture.tap("tab.progress")
        fixture.tap("muscles.history")
        XCTAssertTrue(app.staticTexts["body.empty"].waitForExistence(timeout: 6))
        fixture.tap("tab.workout")
        fixture.tap("workout.logWeight")
        fixture.enter("body.weight", "181.4")
        fixture.tap("body.save")
        XCTAssertTrue(app.buttons["body.save"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.buttons["tab.workout"].isSelected)
        fixture.tap("tab.progress")
        let entry = app.buttons["body.entry.2027-01-15"]
        XCTAssertTrue(entry.waitForExistence(timeout: 6))
        XCTAssertTrue(entry.label.contains("181.4 lb"), entry.label)

        // The same day opens again with what was saved.
        fixture.tap("tab.workout")
        fixture.tap("workout.logWeight")
        XCTAssertTrue(app.textFields["body.weight"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.textFields["body.weight"].value as? String, "181.4")
        fixture.tap("body.cancel")
    }

    func testWeekStaysShortAtTheLargestText() {
        launch(size: "UICTContentSizeCategoryAccessibilityXXXL")
        for id in ["workout.week", "workout.logWeight"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 8), id)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44 - 0.001, id)
            XCTAssertLessThanOrEqual(button.frame.height, 60, id)
            XCTAssertGreaterThanOrEqual(button.frame.width, 44 - 0.001, id)
            XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX, id)
        }
        XCTAssertTrue(app.buttons["workout.oneOff"].isHittable)
    }
}
