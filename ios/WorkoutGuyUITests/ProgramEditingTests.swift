import XCTest

@MainActor
final class ProgramEditingTests: XCTestCase {
    private let app = XCUIApplication()
    private let id = UUID().uuidString
    private let template = "strength + cardio, 5 days"

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = id
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    private func reveal(_ control: XCUIElement, line: UInt = #line) {
        if control.exists && control.isHittable { return }
        if control.wait(for: \.isHittable, toEqual: true, timeout: 2) { return }
        for _ in 0..<6 where !control.exists || !control.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(control.isHittable, control.description, line: line)
    }

    private func tap(_ id: String, line: UInt = #line) {
        let action = app.buttons[id].firstMatch
        reveal(action, line: line)
        XCTAssertTrue(action.isEnabled || action.wait(for: \.isEnabled, toEqual: true, timeout: 4), id, line: line)
        action.tap()
    }

    private func choose(_ prefix: String, _ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", prefix, title)).firstMatch
    }

    private func type(_ id: String, _ text: String) {
        let field = app.textFields[id].firstMatch
        reveal(field)
        field.tap()
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
    }

    private func see(_ title: String, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 6), title, line: line)
    }

    private func createTemplate() {
        tap("workout.newProgram")
        tap("From a template")
        tap(template)
        tap("templates.blank")
        tap("Create program")
        see("Week 1 of 6")
    }

    func testWeekSelectionStartsTheViewedWeekAndKeepsActualProgress() {
        launch()
        createTemplate()
        XCTAssertFalse(app.buttons["week.strength.earlier"].isEnabled)
        tap("week.strength.later")
        XCTAssertEqual(app.buttons["week.strength.choose"].label, "Week 2")
        see("Week 1 of 6")
        XCTAssertFalse(app.buttons["workout.skip.day"].exists)
        tap("week.strength.choose")
        let selected = app.buttons["week.pick.2"]
        XCTAssertTrue(selected.waitForExistence(timeout: 4))
        XCTAssertTrue(selected.isSelected)
        XCTAssertEqual(app.buttons["week.pick.1"].label, "Week 1, this week")
        tap("week.pick.6")
        XCTAssertFalse(app.buttons["week.strength.later"].isEnabled)
        tap("week.strength.current")
        XCTAssertEqual(app.buttons["week.strength.choose"].label, "Week 1, this week")
        XCTAssertTrue(app.buttons["workout.skip.day"].firstMatch.exists)
        tap("week.strength.choose")
        tap("week.pick.3")
        tap("Start strength a, week 3")
        see("\(template) · Week 3")
        see("0 of 19 sets logged")
        app.terminate()
        launch()
        see("\(template) · Week 3")
    }

    func testProgramEditingCyclesTagsRetryAndRelaunch() {
        launch(["-failFirstProgramEdit"])
        createTemplate()
        tap("program.edit.strength")
        tap("edit.cycle.add")
        tap("edit.cycle.plus")
        XCTAssertEqual(app.staticTexts["edit.weeks.total"].label, "18 weeks total")
        tap("edit.cycle.minus")
        type("edit.name", "Summer")
        tap("Done")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        type("edit.tag", "Home  Gym")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertTrue(app.buttons["edit.tag.add"].wait(for: \.isHittable, toEqual: true, timeout: 3))
        tap("edit.tag.add")
        XCTAssertTrue(app.buttons["Remove tag, home gym"].waitForExistence(timeout: 4))
        tap("edit.save")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 6))
        tap("Retry")
        see("Summer")
        see("Week 1 of 12")
        app.terminate()
        launch()
        tap("workout.programs")
        let entry = app.buttons["Current strength program, Summer"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertEqual(entry.value as? String, "home gym")
        entry.tap()
        tap("program.edit.selected")
        tap("edit.weeks.minus")
        tap("edit.save")
        XCTAssertTrue(app.alerts["Review program changes"].waitForExistence(timeout: 4))
        tap("Keep editing")
        tap("edit.cancel")
        tap("Discard edits")
        tap("Cancel")
        see("Week 1 of 12")
        tap("program.edit.strength")
        tap("edit.weeks.plus")
        tap("edit.save")
        see("Week 1 of 13")
    }

    func testProgramEditingReorderArchiveRestoreAndDayNotes() {
        launch()
        createTemplate()
        tap("program.edit.strength")
        let first = choose("edit.day.", "Edit strength a")
        reveal(first)
        let key = first.identifier
        tap(key + ".down")
        XCTAssertTrue(app.buttons[key + ".up"].wait(for: \.isEnabled, toEqual: true, timeout: 4))
        tap(key)
        type("edit.day.name", "Heavy day")
        let notes = app.textFields["edit.day.notes"]
        reveal(notes)
        notes.tap()
        notes.typeText("Stay controlled")
        tap("edit.day.done")
        tap(key)
        let archive = choose("edit.archive.", "Archive dumbbell back squat")
        reveal(archive)
        let exercise = String(archive.identifier.dropFirst("edit.archive.".count))
        let press = choose("edit.archive.", "Archive overhead press")
        reveal(press)
        XCTAssertFalse(app.buttons["edit.exercise.\(exercise).down"].exists)
        XCTAssertFalse(app.buttons["edit.exercise.\(exercise).up"].exists)
        XCTAssertLessThan(archive.frame.midY, press.frame.midY)
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
        let firstHandle = handles.element(boundBy: 0)
        let secondHandle = handles.element(boundBy: 1)
        XCTAssertTrue(firstHandle.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertTrue(secondHandle.isHittable)
        // Hold at the end: a slow Mac shows the lifted row late, and iOS drops
        // nothing when the finger is gone before that.
        firstHandle.press(forDuration: 0.6, thenDragTo: secondHandle, withVelocity: .default, thenHoldForDuration: 1)
        XCTAssertLessThan(press.frame.midY, archive.frame.midY)
        tap("edit.day.done")
        tap("edit.save")
        XCTAssertTrue(app.buttons["edit.save"].waitForNonExistence(timeout: 6))
        app.terminate()
        launch()
        tap("program.edit.strength")
        tap(key)
        reveal(archive)
        XCTAssertTrue(press.isHittable)
        XCTAssertLessThan(press.frame.midY, archive.frame.midY)
        tap("edit.archive.\(exercise)")
        tap("edit.day.done")
        tap("edit.save")
        tap("Save changes")
        // The week label is unchanged by these edits. Wait for the editor to
        // dismiss after saving before terminating the app.
        XCTAssertTrue(app.buttons["edit.save"].waitForNonExistence(timeout: 6))
        see("Week 1 of 6")
        app.terminate()
        launch()
        tap("program.edit.strength")
        let cardio = choose("edit.day.", "Edit cardio a")
        reveal(cardio)
        XCTAssertLessThan(cardio.frame.midY, app.buttons[key].frame.midY)
        tap(key)
        XCTAssertEqual(app.textFields["edit.day.notes"].value as? String, "Stay controlled")
        tap("edit.restore.\(exercise)")
        tap("edit.day.done")
        tap("edit.save")
        see("Week 1 of 6")
        app.expandWorkoutDay("Heavy day")
        see("Stay controlled")
        see("dumbbell back squat")
    }

    func testProgramWeekGridLargeTextAndLongPlan() {
        launch()
        tap("workout.newProgram")
        type("Program name", "Two years")
        let field = app.textFields["draft.weeks"]
        // Weeks is trailing-aligned. Tap after the existing digit before deleting it.
        field.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -13, dy: 0)).tap()
        field.typeText(XCUIKeyboardKey.delete.rawValue + "104")
        XCTAssertEqual(field.value as? String, "104")
        tap("Next: edit program")
        tap("Create program")
        see("Week 1 of 104")
        app.terminate()
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"])
        tap("week.strength.choose")
        let grid = app.buttons["week.pick.104"]
        for _ in 0..<22 where !grid.isHittable { app.swipeUp() }
        XCTAssertTrue(grid.isHittable)
        grid.tap()
        let button = app.buttons["week.strength.choose"]
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertEqual(button.label, "Week 104")
        XCTAssertFalse(app.buttons["week.strength.later"].isEnabled)
        XCTAssertGreaterThanOrEqual(button.frame.height, 43.99)
        XCTAssertGreaterThanOrEqual(button.frame.width, 43.99)
        tap("week.strength.choose")
        XCTAssertTrue(grid.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertTrue(grid.isSelected)
        // The sheet scales its contents on SE. The accessibility tile must still
        // be taller than a full-size standard tile.
        XCTAssertGreaterThan(grid.frame.height, 56)
        grid.tap()
        tap("week.strength.current")
        XCTAssertEqual(button.label, "Week 1, this week")
    }
}
