import XCTest

/// Excel program import, CSV export and account preferences (#121, item 4).
/// Files go through the UUID-scoped -testBackupFiles directory; nothing
/// leaves the simulator.
@MainActor
final class FilesSettingsTests: XCTestCase {
    private let app = XCUIApplication()
    private let id = UUID().uuidString

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = id
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-testBackupFiles"] + flags
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Scrolls the current screen until the element is on screen.
    @discardableResult
    private func reveal(_ identifier: String, above: Bool = false, line: UInt = #line) -> XCUIElement {
        let target = element(identifier)
        if target.settlesOnScreen() { return target }
        // Returning to a tab can restore a position past the requested control.
        for scrollBack in [above, !above] {
            for _ in 0..<6 {
                if scrollBack { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
                if target.settlesOnScreen() { return target }
            }
        }
        XCTFail("Could not reach \(identifier)", line: line)
        return target
    }

    private func tap(_ title: String, line: UInt = #line) {
        let button = app.buttons[title].firstMatch
        if !(button.exists && button.isHittable) { reveal(title, line: line) }
        XCTAssertTrue(button.waitForExistence(timeout: 6), title, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 3), title, line: line)
        button.tap()
    }

    private func message(_ title: String, _ text: String? = nil, line: UInt = #line) {
        let alert = app.alerts[title]
        XCTAssertTrue(alert.waitForExistence(timeout: 6), title, line: line)
        if let text { XCTAssertTrue(alert.staticTexts[text].exists, text, line: line) }
        alert.buttons["OK"].tap()
    }

    private func selected(_ identifier: String) -> Bool {
        let button = app.buttons[identifier].firstMatch
        return button.waitForExistence(timeout: 5) && button.isSelected
    }

    func testSpreadsheetReviewImportExportAndRelaunch() {
        launch(["-sheetProgramFile"])
        tap("tab.account")
        tap("account.exportSets")
        message("Nothing to export", "Log a set first, then export again.")
        tap("workout.files")
        tap("Import from Files")
        XCTAssertTrue(app.buttons["Import as inactive"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Training block"].exists)
        let lower = reveal("sheet.tab.0")
        XCTAssertTrue(lower.label.contains("Lower (Mon)"), lower.label)
        XCTAssertTrue(lower.label.contains("2 logged, 2 skipped"), lower.label)
        let cardio = reveal("sheet.tab.1")
        XCTAssertTrue(cardio.label.contains("Circuit"), cardio.label)
        XCTAssertTrue(cardio.label.contains("0 logged, 2 skipped"), cardio.label)
        // Cancel saves nothing.
        tap("Cancel")
        XCTAssertTrue(app.staticTexts["No programs yet"].waitForExistence(timeout: 5))
        tap("Import from Files")
        tap("Import as inactive")
        message("Program imported")
        let row = app.buttons["program.export.0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue((row.value as? String)?.contains("Just imported") == true)
        tap("Done")
        tap("account.exportSets")
        message("Sets saved")

        app.terminate()
        launch()
        tap("tab.account")
        tap("workout.files")
        let reopened = app.buttons["program.export.0"]
        XCTAssertTrue(reopened.waitForExistence(timeout: 5))
        XCTAssertTrue(reopened.label.contains("Training block"), reopened.label)
        XCTAssertTrue((reopened.value as? String)?.contains("Inactive") == true)
        XCTAssertFalse(app.buttons["program.export.1"].exists)
    }

    func testDamagedSpreadsheetChangesNothing() {
        launch(["-damagedSheet"])
        tap("tab.account")
        tap("workout.files")
        tap("Import from Files")
        let alert = app.alerts["Couldn’t open program"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts[
            "The spreadsheet is damaged or incomplete. Save it again in Excel and choose the new copy."].exists)
        XCTAssertFalse(alert.buttons["Retry"].exists)
        alert.buttons["OK"].tap()
        XCTAssertTrue(app.staticTexts["No programs yet"].waitForExistence(timeout: 5))
    }

    func testUnitAndMarkRetryAfterStorageFailureAndPersist() {
        launch(["-failFirstPreference"])
        tap("tab.account")
        XCTAssertTrue(app.buttons["workout.files"].isHittable)
        XCTAssertTrue(app.buttons["account.plates"].isHittable)
        reveal("settings.unit.lb")
        XCTAssertFalse(selected("settings.unit.lb"))
        XCTAssertFalse(selected("settings.unit.kg"))
        tap("settings.unit.kg")
        let failure = app.alerts["Couldn’t save setting"]
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertTrue(failure.staticTexts["Storage is full. Free up space and try again."].exists)
        XCTAssertFalse(selected("settings.unit.lb"))
        XCTAssertFalse(selected("settings.unit.kg"))
        failure.buttons["Retry"].tap()
        XCTAssertTrue(app.buttons["settings.unit.kg"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        // A fast swipe can leave only the edge of blue below the header
        // and scroll the accent swatch out of the lazy grid.
        if !app.buttons["settings.mark.color.blue"].settlesOnScreen() { app.swipeUp(velocity: .slow) }
        tap("settings.mark.color.blue")
        XCTAssertTrue(app.buttons["settings.mark.color.blue"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(app.buttons["settings.mark.color.accent"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings.mark.color.accent"].isSelected)

        app.terminate()
        launch()
        tap("tab.account")
        reveal("settings.unit.kg")
        XCTAssertTrue(selected("settings.unit.kg"))
        XCTAssertFalse(app.buttons["settings.unit.lb"].isSelected)
        reveal("settings.mark.color.blue")
        XCTAssertTrue(selected("settings.mark.color.blue"))

        tap("tab.workout")
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        let increment = reveal("exercise.increment")
        XCTAssertEqual(increment.value as? String, "2.5")
        XCTAssertTrue(selected("kg"))
        XCTAssertFalse(app.buttons["lb"].isSelected)
    }

    func testStalePreferenceReloadsBeforeSaving() {
        launch(["-stalePreference"])
        tap("tab.account")
        reveal("settings.unit.kg")
        tap("settings.unit.kg")
        message("Settings changed", "Another change was saved first. Check the current settings and try again.")
        // The competing change is shown, not overwritten.
        XCTAssertTrue(selected("settings.unit.kg"))
        reveal("settings.mark.color.blue")
        XCTAssertTrue(selected("settings.mark.color.blue"))
        tap("settings.unit.lb")
        XCTAssertTrue(app.buttons["settings.unit.lb"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(selected("settings.mark.color.blue"))
    }

    func testCountdownAndWorkoutViewMatchTimersAndPersist() {
        launch(["-failFirstPreference"])
        tap("tab.account")
        reveal("settings.countdown.5")
        XCTAssertTrue(selected("settings.countdown.5"))
        tap("settings.countdown.10")
        let failure = app.alerts["Couldn’t save setting"]
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertTrue(selected("settings.countdown.5"))
        XCTAssertFalse(app.buttons["settings.countdown.10"].isSelected)
        failure.buttons["Retry"].tap()
        XCTAssertTrue(app.buttons["settings.countdown.10"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["settings.countdown.5"].isSelected)
        reveal("settings.workoutView.programs")
        XCTAssertTrue(selected("settings.workoutView.programs"))
        tap("settings.workoutView.combined")
        XCTAssertTrue(app.buttons["settings.workoutView.combined"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["settings.workoutView.programs"].isSelected)
        XCTAssertTrue(selected("settings.countdown.10"))

        // Timers shows the countdown chosen here, and a change there shows here.
        tap("tab.workout")
        tap("workout.timers")
        reveal("10s")
        XCTAssertTrue(app.buttons["10s"].isSelected)
        tap("3s")
        XCTAssertTrue(app.buttons["3s"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        tap("timers.back")
        tap("tab.account")
        reveal("settings.countdown.3")
        XCTAssertTrue(app.buttons["settings.countdown.3"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["settings.countdown.10"].isSelected)

        app.terminate()
        launch()
        tap("tab.account")
        reveal("settings.countdown.3")
        XCTAssertTrue(selected("settings.countdown.3"))
        reveal("settings.workoutView.combined")
        XCTAssertTrue(selected("settings.workoutView.combined"))
        XCTAssertFalse(app.buttons["settings.workoutView.programs"].isSelected)
    }

    private func enter(_ field: String, _ text: String, line: UInt = #line) {
        let input = app.textFields[field].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5), field, line: line)
        input.tap()
        input.typeText(text)
    }

    private func createLiftDay() {
        tap("workout.newProgram")
        enter("Program name", "Base")
        tap("Next: edit program")
        tap("Create program")
        XCTAssertTrue(app.buttons["workout.programs"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        tap("Add day")
        enter("Day name", "Lift")
        tap("Save day")
        XCTAssertTrue(app.buttons["Add exercise to Lift"].waitForExistence(timeout: 5))
    }

    /// The Workout tab picker sits above the list, so scroll back up to it.
    private func workoutPicker(_ title: String, line: UInt = #line) -> XCUIElement {
        reveal(title, above: true, line: line)
        let segment = app.buttons[title].firstMatch
        XCTAssertTrue(segment.isHittable, title, line: line)
        return segment
    }

    func testCombinedWorkoutTabFollowsAccountBothWays() {
        let combinedFooter = "Choose By program to edit days, exercises and goals."
        let lift = "Start Lift, Strength · Base · Week 1"
        // By program, the day sits under its program and the row carries no week.
        let liftByProgram = "Start Lift, Strength · Base"
        launch()
        createLiftDay()
        tap("Add exercise to Lift")
        enter("Exercise name", "Row")
        enter("Starting weight", "20")
        tap("Done")
        tap("Save exercise")
        // A cardio program can be active alongside the strength program.
        tap("workout.programs")
        tap("New program")
        tap("program.type")
        tap("Cardio")
        enter("Program name", "Runs")
        tap("Done")
        tap("Next: edit program")
        tap("Create program")
        XCTAssertTrue(app.buttons["workout.programs"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        tap("Add day to Runs, cardio")
        enter("Day name", "Circuit")
        tap("Save day")

        // Two active programs, nothing chosen yet: one section per program.
        XCTAssertTrue(workoutPicker("By program").isSelected)
        XCTAssertFalse(app.buttons["Combined"].isSelected)
        XCTAssertFalse(app.staticTexts[combinedFooter].exists)
        XCTAssertTrue(reveal(liftByProgram).exists)
        XCTAssertFalse(app.buttons[lift].exists)

        // Account changes what the Workout tab shows.
        tap("tab.account")
        reveal("settings.workoutView.programs")
        XCTAssertTrue(selected("settings.workoutView.programs"))
        tap("settings.workoutView.combined")
        XCTAssertTrue(app.buttons["settings.workoutView.combined"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        tap("tab.workout")
        XCTAssertTrue(workoutPicker("Combined").wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["By program"].isSelected)
        let row = reveal(lift)
        XCTAssertEqual(row.value as? String, "Up next")
        reveal(combinedFooter, above: true)

        // The Workout tab picker changes the same setting Account shows.
        workoutPicker("By program").tap()
        XCTAssertTrue(app.buttons["By program"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(app.staticTexts[combinedFooter].waitForNonExistence(timeout: 5))
        XCTAssertTrue(reveal(liftByProgram).exists)
        XCTAssertFalse(app.buttons[lift].exists)
        tap("tab.account")
        reveal("settings.workoutView.programs")
        XCTAssertTrue(app.buttons["settings.workoutView.programs"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["settings.workoutView.combined"].isSelected)

        // Combined chosen on Account survives a relaunch.
        tap("settings.workoutView.combined")
        XCTAssertTrue(app.buttons["settings.workoutView.combined"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.terminate()
        launch()
        XCTAssertTrue(workoutPicker("Combined").isSelected)
        XCTAssertTrue(reveal(lift).exists)
    }

    /// Add to a program day so Account remains available between exercises.
    private func addExercise(_ name: String, unit: String, increment: String, line: UInt = #line) {
        tap("Add exercise to Lift", line: line)
        enter("Exercise name", name, line: line)
        enter("Starting weight", "20", line: line)
        tap("Done", line: line)
        let step = reveal("exercise.increment", line: line)
        XCTAssertEqual(step.value as? String, increment, line: line)
        XCTAssertTrue(app.buttons[unit].waitForExistence(timeout: 5), unit, line: line)
        XCTAssertTrue(app.buttons[unit].isSelected, unit, line: line)
        XCTAssertFalse(app.buttons[unit == "kg" ? "lb" : "kg"].isSelected, line: line)
        tap("Save exercise", line: line)
        XCTAssertTrue(app.buttons["Save exercise"].waitForNonExistence(timeout: 5), line: line)
    }

    private func chooseUnit(_ unit: String, line: UInt = #line) {
        tap("tab.account", line: line)
        tap("settings.unit.\(unit)", line: line)
        XCTAssertTrue(app.buttons["settings.unit.\(unit)"].wait(for: \.isSelected, toEqual: true, timeout: 5),
                      unit, line: line)
        tap("tab.workout", line: line)
        app.expandWorkoutDay("Lift", line: line)
    }

    func testNewExercisesFollowTheChosenUnit() {
        launch()
        createLiftDay()
        // Nothing chosen yet: pounds, as on web.
        addExercise("Row", unit: "lb", increment: "5")
        chooseUnit("kg")
        addExercise("Goblet squat", unit: "kg", increment: "2.5")
        chooseUnit("lb")
        addExercise("Overhead press", unit: "lb", increment: "5")
    }

    func testOwnEmojiMarkIsValidatedAndKept() {
        launch()
        tap("tab.account")
        let field = reveal("settings.mark.custom")
        let use = app.buttons["settings.mark.use"]
        XCTAssertFalse(use.isEnabled)
        field.tap()
        field.typeText("ok")
        field.expectText("ok")
        XCTAssertFalse(use.isEnabled)
        field.clearText()
        field.typeText("🧘")
        XCTAssertTrue(use.wait(for: \.isEnabled, toEqual: true, timeout: 3))
        use.tap()
        let custom = reveal("settings.mark.emoji.custom")
        XCTAssertTrue(custom.wait(for: \.isSelected, toEqual: true, timeout: 5))
        tap("settings.mark.emoji.0")
        XCTAssertTrue(app.buttons["settings.mark.emoji.0"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["settings.mark.emoji.custom"].exists)
    }
}

private extension XCUIElement {
    func clearText() {
        guard let text = value as? String, !text.isEmpty else { return }
        tap()
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count))
    }
}
