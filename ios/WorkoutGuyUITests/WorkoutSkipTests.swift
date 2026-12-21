import XCTest

@MainActor
final class WorkoutSkipTests: XCTestCase {
    private let app = XCUIApplication()
    private let id = UUID().uuidString

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = id
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    private func tap(_ identifier: String, line: UInt = #line) {
        let button = app.buttons[identifier].firstMatch
        for _ in 0..<3 {
            if button.exists || button.waitForExistence(timeout: 1), button.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(button.isHittable || button.wait(for: \.isHittable, toEqual: true, timeout: 4), identifier, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 4), identifier, line: line)
        button.tap()
    }

    private func see(_ text: String, line: UInt = #line) {
        let label = app.staticTexts[text].firstMatch
        XCTAssertTrue(label.exists || label.waitForExistence(timeout: 5), text, line: line)
    }

    private func enter(_ name: String, _ value: String) {
        let field = app.textFields[name].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(value)
    }

    private func create() {
        launch()
        tap("workout.newProgram")
        enter("Program name", "Strength")
        tap("Next: edit program")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Lift")
        tap("Save day")
        see("Lift")
        XCTAssertEqual(app.buttons.matching(identifier: "Add exercise to Lift").count, 1)
        tap("Add exercise to Lift")
        enter("Exercise name", "Row")
        enter("Starting weight", "20")
        tap("Done")
        tap("Save exercise")
        see("Week 1 of 6")
    }

    func testPopulatedHomeKeepsStartVisibleWhenPreviewIsCollapsed() {
        create()
        app.terminate()
        launch()
        let preview = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'workout.preview.'")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.value as? String, "Collapsed")
        XCTAssertFalse(app.buttons["Set manual goal"].exists)
        XCTAssertTrue(app.buttons["Start Lift"].isHittable)
        preview.tap()
        XCTAssertTrue(app.buttons["Set manual goal"].waitForExistence(timeout: 5))
        preview.tap()
        XCTAssertFalse(app.buttons["Set manual goal"].exists)
        tap("Start Lift")
        see("0 of 3 sets logged")
    }

    func testBrowseAPreviousSkipAndExtendTheCompletedProgram() {
        create()
        tap("program.edit.strength")
        for _ in 0..<4 { tap("edit.weeks.minus") }
        tap("edit.save")
        tap("Save changes")
        see("Week 1 of 2")
        tap("workout.skip.day")
        // The skip notice can push the program header above the viewport.
        // Scroll back toward it before using the picker or cycle controls.
        func revealHeader(_ id: String) {
            let control = app.buttons[id]
            for _ in 0..<3 where !control.exists || !control.isHittable { app.swipeDown() }
            XCTAssertTrue(control.isHittable, id)
        }
        revealHeader("week.strength.earlier")
        see("Week 2 of 2")
        tap("week.strength.earlier")
        let choose = app.buttons["week.strength.choose"]
        XCTAssertEqual(choose.label, "Week 1, done")
        see("Week 2 of 2")
        XCTAssertEqual(app.buttons.matching(identifier: "workout.unskip").count, 1)
        tap("week.strength.choose")
        let previous = app.buttons["week.pick.1"]
        XCTAssertTrue(previous.waitForExistence(timeout: 5))
        XCTAssertTrue(previous.isSelected)
        XCTAssertEqual(previous.label, "Week 1, done")
        XCTAssertEqual(app.buttons["week.pick.2"].label, "Week 2, this week")
        tap("week.pick.1")
        tap("week.strength.current")
        tap("workout.skip.day")
        revealHeader("program.cycle.strength")
        see("Program complete")
        tap("program.cycle.strength")
        XCTAssertTrue(app.staticTexts["edit.weeks.total"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["edit.weeks.total"].label, "4 weeks total")
        tap("edit.save")
        see("Week 3 of 4")
        XCTAssertEqual(choose.label, "Week 3, this week")
        tap("week.strength.choose")
        XCTAssertTrue(app.buttons["week.pick.1"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["week.pick.1"].label, "Week 1, done")
        XCTAssertEqual(app.buttons["week.pick.2"].label, "Week 2, done")
        XCTAssertEqual(app.buttons["week.pick.4"].label, "Week 4")
    }

    func testSkipUndoAdvanceUnskipAndStartAfterRelaunch() {
        create()
        tap("workout.skip.day")
        see("Lift skipped.")
        see("Week 2 of 6")
        tap("workout.skip.undo")
        see("Week 1 of 6")
        tap("workout.skip.day")
        see("Week 2 of 6")
        app.terminate()
        launch()
        see("Week 2 of 6")
        XCTAssertFalse(app.buttons["workout.skip.undo"].exists)
        tap("workout.unskip")
        see("Lift unskipped.")
        // Previous-week actions can be below the visible program header.
        if !app.staticTexts["Week 1 of 6"].exists { app.swipeDown() }
        see("Week 1 of 6")
        tap("workout.skip.undo")
        see("Week 2 of 6")
        tap("workout.skip.start")
        see("0 of 3 sets logged")
        app.terminate()
        launch()
        see("0 of 3 sets logged")
        let skipSet = app.buttons["workout.skip"]
        XCTAssertTrue(skipSet.waitForExistence(timeout: 5))
        XCTAssertEqual(skipSet.label, "Skip set")
        XCTAssertFalse(app.buttons["workout.skip.day"].exists)
        tap("Workout options")
        tap("Discard workout")
        tap("Discard")
        see("Week 1 of 6")
        XCTAssertTrue(app.buttons["Start Lift"].exists)
    }

    func testCombinedSkipAndUnskipOnlySelectedProgram() {
        create()
        tap("workout.programs")
        tap("New program")
        tap("program.type")
        tap("Cardio")
        enter("Program name", "Run")
        tap("Done")
        tap("Next: edit program")
        tap("Create program")
        tap("Combined")
        XCTAssertTrue(app.buttons["Start Lift, Strength · Strength · Week 1"].waitForExistence(timeout: 5))
        tap("workout.skip.day")
        see("Lift skipped.")
        see("Week 2 of 6")
        see("Week 1 of 6")
        app.terminate()
        launch()
        XCTAssertTrue(app.buttons["Combined"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Combined"].isSelected)
        tap("workout.unskip")
        let start = app.buttons["Start Lift, Strength · Strength · Week 1"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertEqual(start.value as? String, "Up next")
        XCTAssertFalse(app.staticTexts["Week 2 of 6"].exists)
    }

    func testSkipRestPreservesSetFromFile() {
        // The existing offline goal fixture has a peer log on set two.
        launch(["-testBackupFiles", "-localGoalFile"])
        tap("home.backups")
        tap("Restore from Files")
        let owner = app.switches["backup.owner"].firstMatch
        if !owner.waitForExistence(timeout: 3) || !owner.isHittable || owner.frame.maxY > app.buttons["Restore records"].frame.minY - 16 {
            app.swipeUp()
        }
        owner.switches.firstMatch.tap()
        tap("Restore records")
        let alert = app.alerts["Restore to this iPhone?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Restore"].tap()
        see("backup.restored")
        tap("Done")
        app.expandWorkoutDay()
        see("Set 1 · 60 kg × 8 · Manual")
        XCTAssertFalse(app.buttons["workout.skip.day"].exists)
        tap("workout.skipRest")
        see("Rest of Monday skipped.")
        see("Done this week")
        XCTAssertFalse(app.buttons["workout.unskip"].exists)
        tap("workout.skip.undo")
        app.expandWorkoutDay()
        see("Set 1 · 60 kg × 8 · Manual")
        see("Set 3 · 40 kg × 8")
        XCTAssertFalse(app.staticTexts["Set 2 · 40 kg × 8"].exists)
        tap("workout.skipRest")
        see("Done this week")
        app.terminate()
        launch()
        see("Done this week")
        XCTAssertFalse(app.buttons["workout.unskip"].exists)
        XCTAssertFalse(app.buttons["workout.skipRest"].exists)
    }
}
