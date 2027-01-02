import XCTest

/// Switching spaces in a signed-in account (#122), against the Debug-only
/// synthetic server. both@ has their own programs, a trainer and a client.
@MainActor
final class SpaceSwitchingTests: XCTestCase {
    private let app = XCUIApplication()

    private func open(_ email: String, _ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-checkOfflineLaunch", "-syntheticAccount", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US"] + flags
        app.launch()
        tap("tab.account")
        tap("account.signIn")
        type(email, into: "signIn.email")
        tap("signIn.send")
        XCTAssertTrue(app.staticTexts["signIn.sent"].waitForExistence(timeout: 6))
        type("000000", into: "signIn.code")
        tap("signIn.verify")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 10))
        tap("tab.workout")
    }

    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), id, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 6), id, line: line)
        button.tap()
    }

    private func type(_ text: String, into id: String, line: UInt = #line) {
        let field = app.textFields[id].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6), id, line: line)
        field.tap()
        field.typeText(text)
    }

    private func text(_ label: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }

    /// The Workout tab names this space and shows its program, and no other's.
    private func shows(_ space: String, _ program: String, not others: [String], line: UInt = #line) {
        let chip = app.buttons["workout.space"]
        XCTAssertTrue(chip.waitForExistence(timeout: 12), line: line)
        XCTAssertTrue(chip.wait(for: \.label, toEqual: "Showing \(space). Switch", timeout: 12), chip.label, line: line)
        XCTAssertTrue(text(program).waitForExistence(timeout: 12), program, line: line)
        for other in others { XCTAssertFalse(text(other).exists, other, line: line) }
    }

    func testSwitchingToMyProgramsAndBackToTheTrainer() {
        open("both@example.invalid")
        shows("Training with pat@example.invalid", "Pat plan", not: ["Both plan", "Lee plan"])
        tap("workout.space")
        let trainer = app.buttons["spaces.row.space-pat"]
        XCTAssertTrue(trainer.waitForExistence(timeout: 6))
        XCTAssertTrue(trainer.isSelected)
        XCTAssertFalse(trainer.isEnabled, "the shown space can't be picked again")
        tap("spaces.row.space-both")
        shows("My programs", "Both plan", not: ["Pat plan", "Lee plan"])

        // Back from the Account card, which then opens Workout as web opens Today.
        tap("tab.account")
        XCTAssertTrue(app.descendants(matching: .any)["account.space"].label.contains("My programs"))
        tap("account.switchSpace")
        tap("spaces.row.space-pat")
        shows("Training with pat@example.invalid", "Pat plan", not: ["Both plan", "Lee plan"])
    }

    private var editButtons: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'exercise.edit.'"))
    }

    func testAClientSeesExercisesButCannotEditThem() {
        open("client@example.invalid")
        XCTAssertTrue(text("Coach plan").waitForExistence(timeout: 12))
        app.expandWorkoutDay()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'exercise.settings.'"))
            .firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual(editButtons.count, 0)
    }

    func testATrainerOpensAClientsSpaceAndReturns() {
        open("coach@example.invalid")
        shows("My programs", "Own plan", not: ["Coach plan"])
        tap("workout.space")
        tap("spaces.row.space-coach")
        shows("Casey (client)", "Coach plan", not: ["Own plan"])
        app.expandWorkoutDay()
        XCTAssertTrue(editButtons.firstMatch.waitForExistence(timeout: 6))
        tap("workout.space")
        tap("spaces.row.space-own")
        shows("My programs", "Own plan", not: ["Coach plan"])
    }

    /// The server keeps workout notes in a client's space for the client.
    func testATrainerIsNotOfferedAWorkoutNoteInAClientsSpace() {
        open("coach@example.invalid")
        for (space, program, offered) in [("My programs", "Own plan", true), ("Casey (client)", "Coach plan", false)] {
            if !offered {
                tap("workout.space")
                tap("spaces.row.space-coach")
            }
            shows(space, program, not: [])
            tap("Start A")
            tap("Workout options")
            XCTAssertTrue(app.buttons["Exercise history"].waitForExistence(timeout: 6))
            XCTAssertEqual(app.buttons["Workout note"].exists, offered, space)
            // A workout in progress would keep the trainer in this space.
            tap("Discard workout")
            let alert = app.alerts["Discard this workout?"]
            XCTAssertTrue(alert.waitForExistence(timeout: 6))
            alert.buttons["Discard"].tap()
            XCTAssertTrue(app.buttons["Start A"].waitForExistence(timeout: 8))
        }
    }

    func testTheReplyLineBeingTypedStaysInView() { reply([]) }
    func testTheReplyLineBeingTypedStaysInViewAtTheLargestText() {
        reply(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
    }

    /// A trainer answers their client's note in the workout.
    private func reply(_ size: [String]) {
        open("coach@example.invalid", ["-syntheticClientNote"])
        tap("workout.space")
        tap("spaces.row.space-coach")
        shows("Casey (client)", "Coach plan", not: ["Own plan"])
        tap("Start A")
        let log = app.buttons["workout.log"]
        XCTAssertTrue(log.waitForExistence(timeout: 8))
        if !size.isEmpty {
            app.terminate()
            app.launchArguments += size
            app.launch()
            XCTAssertTrue(log.waitForExistence(timeout: 15))
        }
        let field = app.textFields["note.reply.field"].firstMatch
        app.typeLines(6, into: field)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "reply" + (size.isEmpty ? "" : ", largest")
        shot.lifetime = .keepAlways
        add(shot)
        app.checkLineAboveDone(field)

        tap("keyboard.done")
        let send = app.buttons["note.reply.send"].firstMatch
        for _ in 0..<4 where !send.settlesOnScreen() || send.isUnderHomeBar { app.swipeUp(velocity: .slow) }
        let waiting = app.staticTexts["waiting for your reply"]
        send.tap()
        XCTAssertTrue(waiting.waitForNonExistence(timeout: 10))
    }

    /// On a bad connection a trainer opens a client's space, then goes home
    /// without waiting for it and without signing out.
    private func leavesAClientsSpace(_ flag: String, showing gate: String, line: UInt = #line) {
        open("coach@example.invalid", [flag])
        shows("My programs", "Own plan", not: ["Coach plan"], line: line)
        tap("workout.space", line: line)
        tap("spaces.row.space-coach", line: line)
        XCTAssertTrue(app.descendants(matching: .any)[gate].firstMatch.waitForExistence(timeout: 12), gate, line: line)
        let chip = app.buttons["workout.space"]
        XCTAssertTrue(chip.waitForExistence(timeout: 6), line: line)
        XCTAssertEqual(chip.label, "Showing Casey (client). Switch", line: line)
        XCTAssertEqual(app.buttons.matching(identifier: "workout.space").count, 1, line: line)
        XCTAssertFalse(text("Own plan").exists, line: line)
        XCTAssertFalse(text("Coach plan").exists, line: line)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = gate
        shot.lifetime = .keepAlways
        add(shot)
        tap("workout.space", line: line)
        tap("spaces.row.space-own", line: line)
        shows("My programs", "Own plan", not: ["Coach plan"], line: line)
        XCTAssertFalse(app.descendants(matching: .any)["account.gate"].exists, line: line)
    }

    func testLeavingAClientsSpaceWhileItLoads() {
        leavesAClientsSpace("-syntheticClientLoadStalls", showing: "gate.loading")
    }

    func testLeavingAClientsSpaceWhoseLoadingStopped() {
        leavesAClientsSpace("-syntheticClientLoadFails", showing: "gate.loadingStopped")
    }

    func testTrainerLibraryTagsStayHomeAndClientDeletionExplainsTheOverview() {
        open("librarycoach@example.invalid")
        shows("My programs", "Home plan", not: ["Robin plan"])
        tap("workout.programs")
        XCTAssertTrue(app.buttons["program.filter"].waitForExistence(timeout: 8))
        let own = app.buttons["Inactive strength program, Home block"]
        XCTAssertTrue(own.waitForExistence(timeout: 6))
        XCTAssertEqual(own.value as? String, "strength")
        tap("Cancel")
        tap("workout.space")
        tap("spaces.row.library-client")
        shows("Robin (client)", "Robin plan", not: ["Home plan"])
        tap("workout.programs")
        let old = app.buttons["Inactive strength program, Robin block"]
        XCTAssertTrue(old.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["program.filter"].exists)
        XCTAssertFalse((old.value as? String ?? "").contains("legacy"))
        XCTAssertFalse(text("legacy").exists)

        tap("Current strength program, Robin plan")
        let delete = app.buttons["Delete program"]
        for _ in 0..<4 where !delete.settlesOnScreen() { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(delete.settlesOnScreen())
        tap("Delete program")
        let alert = app.alerts["Delete Robin plan?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@",
            "calendar, progress and your overview of this client")).firstMatch.exists)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 6))
        let edit = app.buttons["program.edit.selected"]
        for _ in 0..<4 where !edit.settlesOnScreen() { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(edit.settlesOnScreen())
        tap("program.edit.selected")
        XCTAssertTrue(app.textFields["edit.name"].waitForExistence(timeout: 6))
        let notes = app.descendants(matching: .any)["edit.notes"].firstMatch
        for _ in 0..<5 where !notes.settlesOnScreen() { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(notes.settlesOnScreen())
        XCTAssertFalse(app.textFields["edit.tag"].exists)
    }

    func testTrainerJournalIsAbsentWhileViewingAClient() {
        open("coach@example.invalid")
        shows("My programs", "Own plan", not: ["Coach plan"])
        tap("tab.progress")
        tap("muscles.history")
        XCTAssertTrue(app.buttons["body.log"].waitForExistence(timeout: 6))
        tap("tab.workout")
        tap("workout.space")
        tap("spaces.row.space-coach")
        shows("Casey (client)", "Coach plan", not: ["Own plan"])
        tap("tab.progress")
        tap("muscles.history")
        XCTAssertTrue(app.staticTexts["progress.empty"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["body.log"].exists)
        XCTAssertFalse(app.staticTexts["body.heading"].exists)
        tap("tab.workout")
        tap("workout.space")
        tap("spaces.row.space-own")
        shows("My programs", "Own plan", not: ["Coach plan"])
        tap("tab.progress")
        tap("muscles.history")
        XCTAssertTrue(app.buttons["body.log"].waitForExistence(timeout: 6))
    }
}
