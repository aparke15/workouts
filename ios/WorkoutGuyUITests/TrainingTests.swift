import XCTest

final class TrainingTests: XCTestCase {
    @MainActor
    func testOfflineRoundRetryReopenAndUndo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-checkOfflineLaunch", "-failFirstLog"]
        app.launch()

        func see(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            let text = app.staticTexts[label].firstMatch
            XCTAssertTrue(text.exists || text.waitForExistence(timeout: 5), label, file: file, line: line)
        }
        func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            let button = app.buttons[label].firstMatch
            if !button.exists || !button.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(button.exists || button.waitForExistence(timeout: 5), label, file: file, line: line)
            button.tap()
        }
        func enter(_ label: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
            let field = app.textFields[label].firstMatch
            XCTAssertTrue(field.exists || field.waitForExistence(timeout: 5), label, file: file, line: line)
            field.tap()
            field.typeText(text)
        }
        func checkGuard() {
            let title = app.staticTexts["home.title"]
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.value as? String, "Network guard active")
        }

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
        enter("Goal reps", "10")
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
        tap("Log set")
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
    }
}
