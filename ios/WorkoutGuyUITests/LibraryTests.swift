import XCTest

// The offline exercise library in the add-exercise and swap forms and in the logger.
// Synthetic names only. Expected suggestions and cues are the web catalog's, as bundled.
@MainActor
final class LibraryTests: XCTestCase {
    private lazy var app = XCUIApplication()

    private func launch() {
        app.launchArguments = ["-checkOfflineLaunch"]
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    private func see(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let text = app.staticTexts[label].firstMatch
        XCTAssertTrue(text.exists || text.waitForExistence(timeout: 5), label, file: file, line: line)
    }

    private func gone(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(!element.exists || element.waitForNonExistence(timeout: 3), element.description, file: file, line: line)
    }

    private func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[label].firstMatch
        if !button.settlesOnScreen() { app.swipeUp() }
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 5), label, file: file, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 3), label, file: file, line: line)
        app.letAlertOpen()
        button.tap()
    }

    private func enter(_ label: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = app.textFields[label].firstMatch
        if label == "Notes: cues, setup, tempo", !field.exists { app.swipeUp() }
        XCTAssertTrue(field.exists || field.waitForExistence(timeout: 5), label, file: file, line: line)
        // The weighted form can leave just the top edge of Notes visible.
        if field.frame.maxY > app.frame.maxY - 34 { app.swipeUp(velocity: .slow) }
        field.tap()
        field.typeText(text)
    }

    private func value(_ label: String) -> String? {
        app.textFields[label].firstMatch.value as? String
    }

    private func createPullDay() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch()
        tap("workout.newProgram")
        enter("Program name", "Library")
        tap("Next: edit program")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Pull")
        tap("Save day")
        see("Pull")
    }

    func testSuggestionsCuesCustomNamesAndCancel() {
        createPullDay()

        // A name of your own: nothing is offered, and it is saved as typed with its notes.
        tap("Add exercise to Pull")
        enter("Exercise name", "Zorb press")
        gone(app.staticTexts["Suggestions"])
        XCTAssertFalse(app.buttons["guide.library"].exists)
        XCTAssertFalse(app.buttons["Coaching cues"].exists)
        enter("Starting weight", "10")
        tap("Done")
        XCTAssertFalse(app.buttons["Use coaching cues"].exists)
        enter("Notes: cues, setup, tempo", "Elbows in")
        tap("Done")
        tap("Save exercise")
        see("Zorb press")

        // An alias offers the proper name. Picking it fills the field. Cancel saves nothing.
        tap("Add exercise to Pull")
        enter("Exercise name", "Rdl")
        see("Suggestions")
        tap("romanian deadlift")
        XCTAssertEqual(value("Exercise name"), "romanian deadlift")
        see("Works hamstrings, glutes, lower back · barbell, dumbbell")
        gone(app.staticTexts["Suggestions"])
        tap("Cancel")
        see("Zorb press")
        XCTAssertFalse(app.staticTexts["romanian deadlift"].exists)
        tap("Add exercise to Pull")
        XCTAssertTrue(app.textFields["Exercise name"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(value("Exercise name"), "romanian deadlift")

        // The whole name, in the person's own capitals: what it works, cues to read, and cues
        // to start the notes from.
        enter("Exercise name", "Goblet squat")
        see("Works quads, glutes, adductors · dumbbell, kettlebell")
        gone(app.staticTexts["Suggestions"])
        let cue = "elbows track inside your knees at the bottom"
        XCTAssertFalse(app.staticTexts[cue].exists)
        XCTAssertGreaterThanOrEqual(app.buttons["Coaching cues"].firstMatch.frame.height, 44 - 0.5)
        tap("Coaching cues")
        see(cue)
        see("General guidance for goblet squat. Your own notes come first.")
        tap("Coaching cues")
        gone(app.staticTexts[cue])
        enter("Starting weight", "20")
        tap("Done")
        if !app.buttons["guide.library"].isHittable { app.swipeDown() }
        tap("guide.library")
        checkGuide("goblet squat")
        tap("guide.done")
        XCTAssertEqual(value("Exercise name"), "Goblet squat")
        tap("Use coaching cues")
        let expected = "\(cue)\nkeep your whole foot planted on the floor\nchest stays tall out of the bottom"
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == %@", expected)).firstMatch.exists)
        gone(app.buttons["Use coaching cues"])
        // With Last set above Notes, the form can unload the name row
        // while the multiline cues are in view. Review both ends.
        app.swipeDown()
        XCTAssertEqual(value("Exercise name"), "Goblet squat")
        tap("Save exercise")
        see("Goblet squat")

        // Notes already written stay when a name is picked, and cues are not offered over them.
        tap("Add exercise to Pull")
        enter("Exercise name", "Bench")
        tap("Done")
        enter("Notes: cues, setup, tempo", "My own cue")
        tap("Done")
        app.swipeDown()
        tap("bench press")
        XCTAssertEqual(value("Exercise name"), "bench press")
        tap("guide.library")
        checkGuide("bench press")
        tap("guide.done")
        enter("Starting weight", "40")
        tap("Done")
        app.swipeUp()
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == %@", "My own cue")).firstMatch.exists)
        XCTAssertFalse(app.buttons["Use coaching cues"].exists)
        tap("Save exercise")
        see("bench press")

        // While logging, the exercise's own notes are shown, not library cues. Also after a relaunch.
        tap("Start Pull")
        see("0 of 9 sets logged")
        see("Zorb press")
        see("Exercise notes")
        see("Elbows in")
        XCTAssertFalse(app.buttons["Coaching cues"].exists)
        app.terminate()
        launch()
        see("Zorb press")
        see("Elbows in")
    }

    func testPickingAJumpFillsLowRepsAndLongerRest() {
        createPullDay()
        tap("Add exercise to Pull")
        app.pick("Reps only")
        enter("Exercise name", "Depth jum")
        tap("depth jump")
        XCTAssertEqual(value("Exercise name"), "depth jump")
        tap("Done")
        XCTAssertEqual(value("Rep range"), "2-3")
        XCTAssertEqual(value("exercise.rest"), "180")
        tap("Save exercise")
        see("depth jump")
    }

    func testSuggestionsCoverEveryMetricAndPickingOneSetsIt() {
        createPullDay()
        tap("Add exercise to Pull")
        XCTAssertTrue(app.buttons["Weight and reps"].isSelected)
        enter("Exercise name", "Plan")
        tap("plank")
        app.textFields["Exercise name"].expectText("plank")
        XCTAssertTrue(app.buttons["Time"].wait(for: \.isSelected, toEqual: true, timeout: 4))
        gone(app.textFields["Starting weight"])
        app.textFields["Time range"].expectText("30s-45s")

        // From a timer too. The metric and its range follow the name.
        tap("Timer")
        let field = app.textFields["Exercise name"]
        field.focus(atEnd: true)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "Goblet squ")
        tap("goblet squat")
        XCTAssertTrue(app.buttons["Weight and reps"].wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertTrue(app.textFields["Starting weight"].waitForExistence(timeout: 4))
        app.textFields["Rep range"].expectText("8-12")
    }

    func testSwapSuggestionsCancelCustomNameAndOfflineCues() {
        createPullDay()
        tap("Add exercise to Pull")
        enter("Exercise name", "Lat pulldown")
        enter("Starting weight", "40")
        tap("Done")
        tap("Save exercise")
        tap("Start Pull")
        see("Lat pulldown")
        see("Set 1 · 40 lb × 12")

        // No notes on it: the library's cues, closed until asked for. Opening them leaves Log set in place.
        let pulldownCue = "keep your chest lifted toward the bar"
        XCTAssertFalse(app.staticTexts[pulldownCue].exists)
        // SwiftUI reports the final hit target while the disclosure is still
        // moving. Wait for the button itself to settle before the next tap.
        func toggleAgain(from state: String) {
            let cues = app.buttons["Coaching cues"].firstMatch
            XCTAssertEqual(cues.value as? String, state)
            let deadline = ContinuousClock.now + .seconds(4)
            var previous = cues.screenshot().pngRepresentation
            var stableSince = ContinuousClock.now
            while ContinuousClock.now < deadline {
                let frame = cues.screenshot().pngRepresentation
                if frame != previous {
                    previous = frame
                    stableSince = .now
                } else if ContinuousClock.now - stableSince >= .milliseconds(150) {
                    tap("Coaching cues")
                    return
                }
            }
            XCTFail("Coaching cues did not settle")
        }
        tap("Coaching cues")
        see(pulldownCue)
        toggleAgain(from: "Expanded")
        gone(app.staticTexts[pulldownCue])
        let position = app.buttons["Log set"].frame.midY
        toggleAgain(from: "Collapsed")
        see(pulldownCue)
        XCTAssertEqual(app.buttons["Log set"].frame.midY, position, accuracy: 1)

        // Similar exercises before anything is typed. Picking one and cancelling changes nothing.
        tap("Swap for today")
        see("Similar exercises")
        tap("guide.suggestion.pull-up negatives")
        checkGuide("pull-up negatives")
        tap("guide.done")
        see("Similar exercises")
        XCTAssertNotEqual(value("Replacement name"), "pull-up negatives")
        tap("assisted pull ups")
        XCTAssertEqual(value("Replacement name"), "assisted pull ups")
        gone(app.staticTexts["Similar exercises"])
        tap("Cancel")
        see("Set 1 · 40 lb × 12")
        see("0 of 3 sets logged")
        XCTAssertFalse(app.staticTexts["assisted pull ups"].exists)
        XCTAssertFalse(app.buttons["Give back"].exists)

        // Any other name still swaps. It has no cues, and the planned exercise's cues don't follow it.
        tap("Swap for today")
        see("Similar exercises")
        enter("Replacement name", "Band thing")
        gone(app.staticTexts["Similar exercises"])
        gone(app.staticTexts["Suggestions"])
        tap("Save swap")
        see("Band thing")
        if !app.staticTexts["For Lat pulldown · 3 open"].exists { app.swipeUp(velocity: .slow) }
        see("For Lat pulldown · 3 open")
        XCTAssertFalse(app.buttons["Coaching cues"].exists)
        XCTAssertFalse(app.staticTexts[pulldownCue].exists)
        tap("Give back")
        app.swipeDown()
        see("Set 1 · 40 lb × 12")

        // A similar exercise with a starting weight. Its own cues are there after an offline relaunch.
        tap("Swap for today")
        tap("pull-up negatives")
        XCTAssertEqual(value("Replacement name"), "pull-up negatives")
        enter("swap.weight", "30")
        tap("Done")
        tap("Save swap")
        see("pull-up negatives")
        if !app.staticTexts["For Lat pulldown · 3 open"].exists { app.swipeUp(velocity: .slow) }
        see("For Lat pulldown · 3 open")
        app.swipeDown()
        see("Set 1 · 30 lb × 12")
        XCTAssertFalse(app.staticTexts[pulldownCue].exists)
        app.terminate()
        launch()
        see("pull-up negatives")
        see("Set 1 · 30 lb × 12")
        tap("Coaching cues")
        see("fight gravity the whole way down, especially near the bottom")
        tap("Log set")
        app.swipeDown()
        see("1 of 3 sets logged")
    }
}

extension LibraryTests {
    private func checkGuide(_ name: String) {
        let heading = app.staticTexts["guide.name"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, name)
        XCTAssertTrue(app.staticTexts["guide.setup"].exists)
    }

    func testAliasPreviewAndProgramGuideKeepOriginalNameAndNotes() {
        createPullDay()
        tap("Add exercise to Pull")
        enter("Exercise name", "Rdl")
        tap("Done")
        tap("guide.library")
        checkGuide("romanian deadlift")
        tap("guide.done")
        XCTAssertEqual(value("Exercise name"), "Rdl")
        enter("Starting weight", "30")
        tap("Done")
        enter("Notes: cues, setup, tempo", "My own cue")
        tap("Done")
        tap("Save exercise")
        see("Rdl")
        let preview = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'guide.program.'")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        preview.tap()
        checkGuide("romanian deadlift")
        tap("guide.done")
        tap("Start Pull")
        see("Rdl")
        if !app.staticTexts["My own cue"].exists { app.swipeUp(velocity: .slow) }
        see("My own cue")
        XCTAssertFalse(app.buttons["Coaching cues"].exists)
        tap("guide.workout")
        checkGuide("romanian deadlift")
        tap("guide.done")
        see("My own cue")
    }
}
