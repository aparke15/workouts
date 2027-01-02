import XCTest

/// Shared with the visual overlay. Only use routes and labels present on the
/// post-split baseline here. Interaction assertions use the new identifiers.
@MainActor
struct ControlsFixture {
    enum State: String, CaseIterable { case empty, typical, long }
    let app = XCUIApplication()

    func open(_ state: State, exercise: String = "Press", flags: [String] = []) {
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
        app.launchEnvironment["TZ"] = "America/New_York"
        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        if app.launchEnvironment["CONTROLS_SIZE"] == "large" {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
        }
        app.launch()
        let title = app.descendants(matching: .any)["home.title"]
        XCTAssertTrue(title.exists || title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
        tap("workout.oneOff")
        tap("Start blank workout")
        // On iOS 18 the page ignores taps until the sheet is gone.
        XCTAssertTrue(app.buttons["Start blank workout"].waitForNonExistence(timeout: 5))
        tap("Add exercise for today")
        if state == .long {
            app.pick("Reps only")
            enter("Exercise name", "Slow tempo glute bridge with controlled lowering and overhead reach")
        } else {
            enter("Exercise name", exercise)
            enter("Starting weight", "20")
        }
        tap("Done")
        tap("Save exercise")
        XCTAssertTrue(app.textFields["actual.reps"].exists || app.textFields["actual.reps"].waitForExistence(timeout: 8))
    }

    func populate(_ state: State) {
        if state == .typical {
            enter("actual.weight", "42.5")
            tap("Done")
        }
        if state != .empty {
            enter("actual.reps", state == .long ? "1234.5" : "8")
            tap("Done")
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    }

    func tap(_ id: String) {
        let button = app.buttons[id].firstMatch
        // Form and List create offscreen controls lazily.
        if id == "Save exercise" || id.hasPrefix("actual.") || id == "workout.log" {
            if !button.settlesOnScreen() { app.swipeUp(velocity: .slow) }
        }
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 6), id)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 5), id)
        app.letAlertOpen()
        button.tap()
    }

    func enter(_ id: String, _ text: String) {
        let field = app.textFields[id]
        XCTAssertTrue(field.exists || field.waitForExistence(timeout: 6), id)
        field.focus()
        field.typeText(text)
    }
}
