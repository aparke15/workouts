import XCTest

@MainActor
final class TrainingTests: XCTestCase {
    private lazy var app = XCUIApplication()

    func testOfflineRoundRetryReopenAndUndo() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-checkOfflineLaunch", "-failFirstLog"]
        app.launch()

        checkGuard()
        enter("Program name", "Strength")
        tap("Create program")
        for name in ["Upper", "Lower"] {
            tap("Add day")
            enter("Day name", name)
            tap("Save day")
            see(name)
        }
        for (name, weight) in [("Press", "20"), ("Row", "12.5")] {
            tap("Add exercise to Upper")
            enter("Exercise name", name)
            enter("Starting weight", weight)
            tap("Done")
            tap("Save exercise")
            see(name)
        }
        tap("Superset with next")
        see("A1 · Press")
        see("A2 · Row")
        tap("Set manual goal")
        replace("goal.reps", from: "12", with: "10")
        tap("Save goal")
        see("Set 1 · 20 kg × 10 · Manual")
        tap("Start Upper")
        see("0 of 6 sets logged")
        see("A1 · Press")
        enter("actual.weight", "21.5")
        tap("Done")
        tap("Log set")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        see("0 of 6 sets logged")
        tap("Retry")
        see("1 of 6 sets logged")
        see("21.5 kg × 10 logged")
        see("A2 · Row")
        // Undo is already visible. The next Log set occupies the same position.
        let logButton = app.buttons["Log set"]
        XCTAssertTrue(logButton.wait(for: \.isEnabled, toEqual: true, timeout: 3))
        let position = logButton.frame.midY
        logButton.doubleTap()
        XCTAssertEqual(logButton.frame.midY, position, accuracy: 1)
        see("2 of 6 sets logged")
        see("Set 2 · 20 kg × 12")
        app.terminate()

        app.launchArguments = ["-checkOfflineLaunch"]
        app.launch()
        checkGuard()
        see("2 of 6 sets logged")
        see("A1 · Press")
        tap("Undo last set")
        see("1 of 6 sets logged")
        see("A2 · Row")
        enter("actual.reps", "11")
        tap("Done")
        tap("Log set")
        see("2 of 6 sets logged")
        see("A1 · Press")
        see("12.5 kg × 11 logged")
        app.terminate()
        app.launch()
        checkGuard()
        see("2 of 6 sets logged")
        see("12.5 kg × 11 logged")
        see("Set 2 · 20 kg × 12")
        for count in 3...6 {
            XCTAssertTrue(logButton.wait(for: \.isEnabled, toEqual: true, timeout: 3))
            logButton.doubleTap()
            see("\(count) of 6 sets logged")
            if count < 6 { XCTAssertEqual(logButton.frame.midY, position, accuracy: 1) }
        }
        XCTAssertTrue(app.buttons["Finish workout"].waitForExistence(timeout: 3))
    }

    private func see(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let text = app.staticTexts[label].firstMatch
        XCTAssertTrue(text.exists || text.waitForExistence(timeout: 5), label, file: file, line: line)
    }
    private func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[label].firstMatch
        if !button.exists || !button.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 5), label, file: file, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 3))
        button.tap()
    }
    private func enter(_ label: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = app.textFields[label].firstMatch
        XCTAssertTrue(field.exists || field.waitForExistence(timeout: 5), label, file: file, line: line)
        field.tap()
        field.typeText(text)
    }
    private func checkGuard() {
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    private func replace(_ label: String, from old: String, with text: String) {
        let field = app.textFields[label]
        XCTAssertTrue(field.exists || field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, old)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + text)
        XCTAssertEqual(field.value as? String, text)
    }

    func testGoalPickerZeroRepsAndCorrectedFinish() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
        app.launchArguments = ["-checkOfflineLaunch"]
        app.launch()
        checkGuard()
        enter("Program name", "Progression")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Pull")
        tap("Save day")
        tap("Add exercise to Pull")
        enter("Exercise name", "Row")
        enter("Starting weight", "20")
        tap("Done")
        tap("Save exercise")
        see("Set 1 · 20 kg × 12")
        tap("Set manual goal")
        replace("goal.weight", from: "20", with: "25")
        replace("goal.reps", from: "12", with: "10")
        tap("Done")
        let future = app.switches["Apply to future weeks"]
        // The accessibility element spans the whole row. Tap the switch on the trailing edge.
        future.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(future.value as? String, "1")
        tap("Save goal")
        see("Set 1 · 25 kg × 10 · Manual")
        tap("Set manual goal")
        checkGoal(weight: "25", reps: "10", future: true)
        tap("goal.set")
        tap("Set 2 · 20 kg × 12")
        checkGoal(weight: "20", reps: "12", future: false)
        tap("goal.set")
        tap("Set 1 · 25 kg × 10 · Manual")
        checkGoal(weight: "25", reps: "10", future: true)
        replace("goal.reps", from: "10", with: "0")
        XCTAssertFalse(app.buttons["Save goal"].isEnabled)
        replace("goal.reps", from: "0", with: "9")
        tap("Save goal")
        see("Set 1 · 25 kg × 9 · Manual")
        tap("Start Pull")
        enter("actual.reps", "0")
        tap("Done")
        tap("Log set")
        see("25 kg × 0 logged")
        tap("Log set")
        see("2 of 3 sets logged")
        tap("Log set")
        see("3 of 3 sets logged")
        app.terminate()

        // Reopen eight days later with a test clock scoped to this database.
        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800691200000"
        app.launch()
        checkGuard()
        see("25 kg × 0 logged")
        tap("Finish workout")
        enter("Active minutes", "10081")
        XCTAssertFalse(app.buttons["Save and finish"].isEnabled)
        tap("Cancel")
        see("3 of 3 sets logged")
        XCTAssertTrue(app.buttons["Undo last set"].exists)
        tap("Finish workout")
        enter("Active minutes", "45")
        tap("Save and finish")
        see("Week 2 of 4")
        see("Set 1 · 25 kg × 9")
        app.terminate()
        app.launch()
        see("Week 2 of 4")
        XCTAssertFalse(app.buttons["Finish workout"].exists)
    }

    private func checkGoal(weight: String, reps: String, future: Bool) {
        XCTAssertEqual(app.textFields["goal.weight"].value as? String, weight)
        XCTAssertEqual(app.textFields["goal.reps"].value as? String, reps)
        XCTAssertEqual(app.switches["Apply to future weeks"].value as? String, future ? "1" : "0")
    }
}
