import XCTest

@MainActor
final class ProgramLineupTests: XCTestCase {
    private let app = XCUIApplication()
    private let id = UUID().uuidString

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = id
        app.launchArguments = ["-checkOfflineLaunch", "-testBackupFiles", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        app.launch()
        let header = app.staticTexts["home.title"]
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertEqual(header.value as? String, "Network guard active")
    }

    private func tap(_ name: String, line: UInt = #line) {
        let button = app.buttons[name].firstMatch
        if !button.settlesOnScreen() { app.swipeUp() }
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 5), name, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 4), name, line: line)
        button.tap()
    }

    private func type(_ field: String, _ value: String) {
        let input = app.textFields[field].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5), field)
        input.tap()
        input.typeText(value)
    }

    private func see(_ text: String, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 5), text, line: line)
    }

    private func create(_ name: String, first: Bool = false, cardio: Bool = false) {
        if first {
            tap("workout.newProgram")
        } else {
            tap("workout.programs")
            tap("New program")
        }
        if cardio {
            tap("program.type")
            tap("Cardio")
        }
        type("Program name", name)
        if !first { tap("Done") }
        tap("Next: edit program")
        if !first && !cardio { tap("Keep inactive") }
        tap("Create program")
        XCTAssertTrue(app.buttons["workout.programs"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    private func select(_ name: String) {
        tap("workout.programs")
        tap(name)
    }

    func testProgramTagFilterKeepsCurrentAndNarrowsTheInactiveList() {
        launch()
        create("Base", first: true)
        create("Build")
        create("Peak")
        select("Inactive strength program, Build")
        tap("program.edit.selected")
        let field = app.textFields["edit.tag"]
        XCTAssertTrue(app.textFields["edit.name"].waitForExistence(timeout: 5))
        for _ in 0..<4 where !field.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(field.isHittable)
        field.tap()
        field.typeText(" Home  Gym ")
        tap("edit.save")
        XCTAssertTrue(app.buttons["workout.programs"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        tap("workout.programs")
        let base = app.buttons["Current strength program, Base"]
        let build = app.buttons["Inactive strength program, Build"]
        let peak = app.buttons["Inactive strength program, Peak"]
        XCTAssertTrue(peak.waitForExistence(timeout: 5))
        XCTAssertEqual(build.value as? String, "home gym")
        tap("program.filter")
        tap("home gym")
        XCTAssertTrue(peak.waitForNonExistence(timeout: 4))
        XCTAssertTrue(base.exists)
        XCTAssertTrue(build.exists)
        tap("program.filter")
        tap("All tags")
        XCTAssertTrue(peak.waitForExistence(timeout: 4))
    }

    func testQueueDisplacementCancellationEndAndReopen() {
        launch()
        create("Base", first: true)
        create("Build")
        create("Peak")
        select("Inactive strength program, Build")
        tap("Queue after Base")
        see("Queued next · Build")
        select("Queued strength program, Build")
        tap("Take out of queue")
        select("Inactive strength program, Build")
        tap("Queue after Base")
        select("Inactive strength program, Peak")
        tap("Make current")
        see("Base (current) will become inactive. Its logs stay saved.")
        see("Build (queued) will become inactive. Its logs stay saved.")
        tap("Cancel")
        app.terminate()
        launch()
        see("Queued next · Build")
        select("Current strength program, Base")
        tap("End program")
        see("Build will become current.")
        tap("Confirm end")
        see("Build")
        select("Ended strength program, Base")
        tap("Reopen program")
        select("Inactive strength program, Peak")
        tap("Make current")
        tap("Confirm change")
        app.terminate()
        launch()
        see("Peak")
        tap("workout.programs")
        XCTAssertTrue(app.buttons["Inactive strength program, Build"].exists)
        XCTAssertTrue(app.buttons["Inactive strength program, Base"].exists)
    }

    func testCombinedProgramsKeepIndependentWeeksAndRunningWorkout() {
        launch()
        create("Base", first: true)
        tap("Add day")
        type("Day name", "Lift")
        tap("Save day")
        tap("Add exercise to Lift")
        type("Exercise name", "Row")
        type("Starting weight", "20")
        tap("Done")
        tap("Save exercise")
        create("Runs", cardio: true)
        tap("Add day to Runs, cardio")
        type("Day name", "Circuit")
        tap("Save day")
        tap("Add exercise to Circuit, Cardio · Runs")
        tap("Time")
        type("Exercise name", "Zone 2 jog")
        XCTAssertFalse(app.textFields["Starting weight"].exists)
        tap("Done")
        tap("Save exercise")
        app.terminate()
        launch()
        tap("Combined")
        app.terminate()
        launch()
        XCTAssertTrue(app.buttons["Combined"].isSelected)
        tap("Start Lift, Strength · Base · Week 1")
        XCTAssertFalse(app.buttons["workout.programs"].exists)
        for count in 1...3 {
            tap("Log set")
            see("\(count) of 3 sets logged")
        }
        app.terminate()
        launch()
        XCTAssertFalse(app.buttons["workout.programs"].exists)
        tap("Finish workout")
        see("Week 2 of 6")
        app.terminate()
        launch()
        see("Week 2 of 6")
        see("Week 1 of 6")
        XCTAssertTrue(app.buttons["Combined"].isSelected)
        for label in ["Start Lift, Strength · Base · Week 2", "Start Circuit, Cardio · Runs · Week 1"] {
            let start = app.buttons[label]
            if !start.exists { app.swipeUp() }
            XCTAssertTrue(start.waitForExistence(timeout: 5), label)
            XCTAssertEqual(start.value as? String, "Up next")
        }
        tap("Start Circuit, Cardio · Runs · Week 1")
        see("Runs · Week 1")
        XCTAssertEqual(app.staticTexts["home.title"].label, "Circuit")
        see("Zone 2 jog")
        see("0 of 3 sets logged")
        see("Set 1 · 45 seconds")
        tap("Add five seconds")
        XCTAssertEqual(app.textFields["actual.seconds"].value as? String, "50")
        tap("Log set")
        see("1 of 3 sets logged")
        app.terminate()
        launch()
        see("Set 2 · 45 seconds")
        tap("Skip set")
        tap("Log set")
        tap("Finish workout")
        for label in ["Start Lift, Strength · Base · Week 2", "Start Circuit, Cardio · Runs · Week 2"] {
            if !app.buttons[label].exists { app.swipeUp() }
            XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 5), label)
        }
    }

    func testChooseAnImportedProgramAndKeepOriginalInactive() {
        launch()
        create("Base", first: true)
        tap("tab.account")
        tap("workout.files")
        tap("program.export.0")
        tap("OK")
        tap("Import from Files")
        tap("Import as inactive")
        tap("OK")
        tap("Done")
        tap("tab.workout")
        tap("workout.programs")
        let inactive = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Inactive strength program, Base")).firstMatch
        XCTAssertTrue(inactive.waitForExistence(timeout: 5))
        inactive.tap()
        tap("Make current")
        tap("Confirm change")
        app.terminate()
        launch()
        tap("tab.account")
        tap("workout.files")
        let copy = app.buttons["program.export.0"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertTrue((copy.value as? String)?.contains("Active") == true)
        XCTAssertTrue((app.buttons["program.export.1"].value as? String)?.contains("Inactive") == true)
    }
}

extension ProgramLineupTests {
    private func replaceField(_ label: String, _ old: String, _ value: String) {
        let field = app.textFields[label]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, old)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + value)
        XCTAssertEqual(field.value as? String, value)
        tap("Done")
    }

    func testProgramDraftScratchResumeInactiveTemplateAndDiscard() {
        launch()
        let template = "strength + cardio, 5 days"
        tap("workout.newProgram")
        tap("From a template")
        tap(template)
        tap("Next: edit program")
        see("New strength program · Not created yet")
        see("6 weeks")
        tap("Create program")
        see("Week 1 of 6")

        tap("workout.programs")
        tap("New program")
        type("Program name", "home block")
        tap("Done")
        replaceField("draft.weeks", "6", "4")
        tap("Next: edit program")
        see("4 weeks")
        tap("Add day")
        type("Day name", "full body")
        tap("Save day")
        tap("full body")
        tap("Add exercise to full body")
        type("Exercise name", "Row")
        tap("Done")
        tap("Save exercise")
        see("Row")
        XCTAssertFalse(app.buttons["Start full body"].exists)
        app.swipeDown()
        tap("Leave draft")
        see("Week 1 of 6")
        app.terminate()
        launch(["-failFirstDraftFinish"])
        tap("workout.programs")
        XCTAssertFalse(app.buttons["Inactive strength program, home block"].exists)
        tap("New program")
        tap("Continue home block")
        see("4 weeks")
        see("\(template), the current strength program, will become inactive. Existing logs stay saved.")
        tap("Keep inactive")
        tap("Create program")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        see("home block created. Find it under Inactive in Programs.")
        see("Week 1 of 6")
        tap("workout.programs")
        XCTAssertTrue(app.buttons["Inactive strength program, home block"].waitForExistence(timeout: 5))
        tap("New program")
        XCTAssertFalse(app.buttons["Continue home block"].exists)
        tap("From a template")
        tap(template)
        tap("Next: edit program")
        tap("Rename program")
        replaceField("Program name", template, "summer block")
        tap("Save name")
        see("summer block")
        tap("Remove last week")
        see("5 weeks")
        tap("Create program")
        tap("Keep editing")
        see("New strength program · Not created yet")
        tap("Create program")
        tap("Create and make current")
        see("Week 1 of 5")
        see("summer block")

        tap("workout.programs")
        XCTAssertTrue(app.buttons["Inactive strength program, \(template)"].exists)
        tap("New program")
        type("Program name", "maybe later")
        tap("Done")
        tap("Next: edit program")
        tap("Discard draft")
        tap("Keep editing")
        see("maybe later")
        tap("Discard draft")
        tap("Discard")
        see("Week 1 of 5")
        app.terminate()
        launch()
        tap("workout.programs")
        tap("New program")
        XCTAssertFalse(app.buttons["Continue maybe later"].exists)
    }
}

extension ProgramLineupTests {
    func testProgramDraftDisplacementNumbersBothMatchingNames() {
        launch()
        create("Block", first: true)
        create("Block")
        select("Inactive strength program, Block (1 of 2)")
        tap("Queue after Block (2 of 2)")
        tap("workout.programs")
        XCTAssertTrue(app.buttons["Current strength program, Block (2 of 2)"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Queued strength program, Block (1 of 2)"].exists)
        tap("New program")
        type("Program name", "Replacement")
        tap("Done")
        tap("Next: edit program")
        let review = "Block (2 of 2), the current strength program, will become inactive. "
            + "Block (1 of 2) will leave the queue and become inactive. Existing logs stay saved."
        let expected = NSPredicate(format: "label == %@", review)
        XCTAssertTrue(app.staticTexts.matching(expected).firstMatch.waitForExistence(timeout: 5))
        tap("Create program")
        let alert = app.alerts["Make Replacement current?"]
        XCTAssertTrue(alert.staticTexts.matching(expected).firstMatch.waitForExistence(timeout: 5))
        tap("Create and make current")
        see("Replacement")
        tap("workout.programs")
        XCTAssertTrue(app.buttons["Current strength program, Replacement"].waitForExistence(timeout: 5))
        for n in 1...2 {
            XCTAssertTrue(app.buttons["Inactive strength program, Block (\(n) of 2)"].exists)
        }
    }
}

extension ProgramLineupTests {
    func testProgramCopyTrainedDuplicateRetryAndTemplateRelaunch() {
        launch(["-failFirstProgramCopy"])
        create("Block", first: true)
        tap("Add day")
        type("Day name", "Lift")
        tap("Save day")
        tap("Add exercise to Lift")
        type("Exercise name", "Row")
        type("Starting weight", "20")
        tap("Done")
        tap("Save exercise")
        tap("Start Lift")
        for count in 1...3 {
            tap("Log set")
            see("\(count) of 3 sets logged")
        }
        tap("Finish workout")
        see("Week 2 of 6")

        select("Current strength program, Block")
        tap("Duplicate")
        replaceField("Program name", "Block copy", "Cancelled")
        tap("Cancel")
        tap("workout.programs")
        XCTAssertFalse(app.buttons["Inactive strength program, Cancelled"].exists)
        tap("Current strength program, Block")
        tap("Duplicate")
        replaceField("Program name", "Block copy", "Winter")
        tap("Save")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        see("Winter created. Find it under Inactive in Programs.")
        see("Week 2 of 6")

        select("Current strength program, Block")
        tap("Save as template")
        replaceField("Template name", "Block", "My routine")
        tap("Save")
        see("My routine saved as a template. Find it in New program.")
        app.terminate()
        launch()
        see("Week 2 of 6")
        tap("workout.programs")
        XCTAssertTrue(app.buttons["Inactive strength program, Winter"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Inactive strength program, My routine"].exists)
        tap("New program")
        tap("From a template")
        tap("My routine")
        replaceField("Program name", "My routine", "Summer")
        tap("Next: edit program")
        tap("Lift")
        app.swipeUp()
        see("Row")
        app.swipeDown()
        tap("Keep inactive")
        tap("Create program")
        see("Summer created. Find it under Inactive in Programs.")
        select("Inactive strength program, Summer")
        tap("Make current")
        tap("Confirm change")
        see("Week 1 of 6")
        tap("Start Lift")
        see("0 of 3 sets logged")
        XCTAssertEqual(app.textFields["actual.weight"].value as? String, "20")
    }
}

extension ProgramLineupTests {
    func testProgramResultsNextDraftCancelRetryAndRelaunch() {
        launch()
        create("Block", first: true)
        tap("Add day")
        type("Day name", "Lift")
        tap("Save day")
        tap("Add exercise to Lift")
        type("Exercise name", "Row")
        type("Starting weight", "20")
        tap("Done")
        tap("Save exercise")
        tap("Start Lift")
        for count in 1...3 {
            tap("Log set")
            see("\(count) of 3 sets logged")
        }
        tap("Finish workout")
        see("Week 2 of 6")
        select("Current strength program, Block")
        tap("Program results")
        see("3 of 18 sets done")
        see("100% at or above goal")
        XCTAssertFalse(app.buttons["Start next program"].exists)
        tap("Back to program")
        tap("Save as template")
        replaceField("Template name", "Block", "Routine")
        tap("Save")
        see("Routine saved as a template. Find it in New program.")
        select("Current strength program, Block")
        tap("End program")
        tap("Confirm end")
        app.terminate()
        launch(["-failFirstProgramCopy"])
        select("Ended strength program, Block")
        tap("Delete program")
        let endedAlert = app.alerts["Delete Block?"]
        XCTAssertTrue(endedAlert.waitForExistence(timeout: 5))
        XCTAssertTrue(endedAlert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "calendar and progress")).firstMatch.exists)
        XCTAssertFalse(endedAlert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "end the program instead")).firstMatch.exists)
        endedAlert.buttons["Cancel"].tap()
        tap("Program results")
        see("3 of 18 sets done")
        tap("Start next program")
        let field = "next.weight.Lift.1"
        app.swipeUp()
        replaceField(field, "22.5", "42")
        tap("Cancel")
        tap("workout.programs")
        tap("New program")
        XCTAssertFalse(app.buttons["Continue Block (next)"].exists)
        tap("Cancel")
        select("Ended strength program, Block")
        tap("Start next program")
        tap("Routine · Template · 6 weeks")
        replaceField("Program name", "Block (next)", "Summer")
        app.swipeUp()
        replaceField(field, "22.5", "33")
        tap("Next: edit program")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        tap("Leave draft")
        app.terminate()
        launch()
        tap("workout.programs")
        tap("New program")
        tap("Continue Summer")
        tap("Create program")
        see("Week 1 of 6")
        select("Ended strength program, Block")
        tap("Program results")
        see("3 of 18 sets done")
        tap("Cancel")
        tap("Start Lift")
        see("0 of 3 sets logged")
        XCTAssertEqual(app.textFields["actual.weight"].value as? String, "33")
    }
}

extension ProgramLineupTests {
    /// At large text the week leaves the top to the program, so a small phone still shows Start workout.
    func testLargeTextPutsTheWeekBelowTheProgram() {
        launch()
        create("Block", first: true)
        let week = app.buttons["workout.week"], program = app.buttons["program.edit.strength"]
        XCTAssertTrue(program.waitForExistence(timeout: 8))
        XCTAssertLessThan(week.frame.maxY, program.frame.minY)
        app.terminate()
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"])
        XCTAssertTrue(program.waitForExistence(timeout: 8))
        XCTAssertTrue(week.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(week.frame.minY, program.frame.maxY)
    }

    func testFinishedProgramOffersTheNextOneFromTheWorkoutTab() {
        launch()
        create("Block", first: true)
        XCTAssertFalse(app.buttons["workout.startNext"].exists)
        select("Current strength program, Block")
        tap("End program")
        tap("Confirm end")
        see("Done. Nice work.")
        see("Block")
        tap("workout.results")
        see("0 of 0 sets done")
        tap("Cancel")
        tap("workout.startNext")
        XCTAssertTrue(app.textFields["Program name"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["Program name"].value as? String, "Block (next)")
        tap("Next: edit program")
        tap("Create program")
        see("Week 1 of 6")
        XCTAssertFalse(app.buttons["workout.startNext"].exists)
    }

    func testProgramRecoveryUntrainedImmediateDeleteAndUndo() {
        launch()
        create("Spare", first: true)
        select("Current strength program, Spare")
        tap("Delete program")
        see("Spare deleted.")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.buttons["Recently deleted"].exists)
        tap("Undo")
        see("Spare restored.")
        select("Current strength program, Spare")
        tap("Delete program")
        see("Spare deleted.")
        app.terminate()
        launch()
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Undo"].exists)
        XCTAssertFalse(app.buttons["Recently deleted"].exists)
    }

    func testProgramRecoveryConfirmationExpiryRetryHistoryAndRelaunch() {
        launch(["-failFirstRecovery"])
        create("Block", first: true)
        tap("Add day")
        type("Day name", "Lift")
        tap("Save day")
        tap("Add exercise to Lift")
        type("Exercise name", "Row")
        type("Starting weight", "20")
        tap("Done")
        tap("Save exercise")
        tap("Start Lift")
        XCTAssertFalse(app.buttons["workout.programs"].exists)
        for count in 1...3 {
            tap("Log set")
            see("\(count) of 3 sets logged")
        }
        tap("Finish workout")
        see("Week 2 of 6")
        create("Block")
        select("Current strength program, Block (2 of 2)")
        tap("Delete program")
        let alert = app.alerts["Delete Block (2 of 2)?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "calendar and progress")).firstMatch.exists)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "end the program instead")).firstMatch.exists)
        alert.buttons["Cancel"].tap()
        tap("Delete program")
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Delete"].tap()
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        see("Block (2 of 2) deleted.")
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.exists)
        XCTAssertTrue(undo.waitForNonExistence(timeout: 8))
        tap("tab.calendar")
        see("No workouts")
        app.terminate()
        launch(["-failFirstRecovery"])
        tap("Recently deleted")
        tap("Restore strength program, Block")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        see("Week 2 of 6")
        XCTAssertFalse(app.buttons["Recently deleted"].exists)
        app.terminate()
        launch()
        see("Week 2 of 6")
        select("Current strength program, Block (2 of 2)")
        tap("Program results")
        see("3 of 18 sets done")
        tap("Cancel")
        tap("tab.calendar")
        see("1 workout this month")
        XCTAssertTrue(app.buttons["Edit Lift"].waitForExistence(timeout: 5))
    }
}

extension ProgramLineupTests {
    func testProgramRecoveryDuplicateDeletedNamesStayDistinct() {
        launch()
        for day in ["Pull", "Push"] {
            create("Block", first: true)
            tap("Add day")
            type("Day name", day)
            tap("Save day")
            tap("Add exercise to \(day)")
            type("Exercise name", "Row")
            type("Starting weight", "20")
            tap("Done")
            tap("Save exercise")
            tap("Start \(day)")
            for count in 1...3 {
                tap("Log set")
                see("\(count) of 3 sets logged")
            }
            tap("Finish workout")
            see("Week 2 of 6")
            select("Current strength program, Block")
            tap("Delete program")
            let alert = app.alerts["Delete Block?"]
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            alert.buttons["Delete"].tap()
            see("Block deleted.")
        }
        app.terminate()
        launch()
        tap("Recently deleted")
        XCTAssertTrue(app.buttons["Restore strength program, Block (1 of 2)"].waitForExistence(timeout: 5))
        tap("Restore strength program, Block (2 of 2)")
        see("Week 2 of 6")
        XCTAssertTrue(app.buttons["Start Pull"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Start Push"].exists)
        // The first recovery switches from setup to the current program.
        // Its Recently deleted section starts collapsed again.
        tap("Recently deleted")
        tap("Restore strength program, Block")
        XCTAssertTrue(app.buttons["Start Push"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Recently deleted"].exists)
        tap("workout.programs")
        XCTAssertTrue(app.buttons["Current strength program, Block (1 of 2)"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Inactive strength program, Block (2 of 2)"].exists)
    }
}
