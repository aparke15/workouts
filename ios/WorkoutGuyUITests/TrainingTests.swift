import XCTest

// XCTest distributes UI classes across parallel simulator workers.
@MainActor
class TrainingCase: XCTestCase {
    fileprivate lazy var app = XCUIApplication()
}

final class TrainingTests: TrainingCase {
    func testOfflineRoundRetryReopenAndUndo() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-checkOfflineLaunch", "-failFirstLog"]
        app.launch()

        checkGuard()
        tap("workout.newProgram")
        enter("Program name", "Strength")
        tap("Next: edit program")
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
        see("Set 1 · 20 lb × 10 · Manual")
        tap("Start Upper")
        see("0 of 6 sets logged")
        see("A1 · Press")
        enter("actual.weight", "21.5")
        tap("Done")
        tap("workout.log")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        see("0 of 6 sets logged")
        tap("Retry")
        see("1 of 6 sets logged")
        see("No rest")
        seeLog("21.5 lb × 10 logged")
        see("A2 · Row")
        // Undo is already visible. The next Log set occupies the same position.
        let logButton = app.buttons["workout.log"]
        XCTAssertTrue(logButton.wait(for: \.isEnabled, toEqual: true, timeout: 3))
        let position = logButton.frame.midY
        let offset = position - app.buttons["Undo last set"].frame.midY
        logButton.doubleTap()
        XCTAssertEqual(logButton.frame.midY, position, accuracy: 1)
        see("2 of 6 sets logged")
        // The Rest header can be the last visible row, with its label still offscreen.
        seeLog("Press + Row")
        see("Set 2 · 20 lb × 12")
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
        // Keyboard avoidance can leave the progress header outside the lazy list.
        if !app.staticTexts["1 of 6 sets logged"].exists { app.swipeDown() }
        tap("workout.log")
        see("2 of 6 sets logged")
        see("A1 · Press")
        seeLog("12.5 lb × 11 logged")
        app.terminate()
        app.launch()
        checkGuard()
        see("2 of 6 sets logged")
        seeLog("12.5 lb × 11 logged")
        see("Set 2 · 20 lb × 12")
        // Relaunch and manual history scrolling can shift the entire list.
        // Check the same layout, then absolute position across every double tap.
        let resumed = logButton.frame.midY
        XCTAssertEqual(resumed - app.buttons["Undo last set"].frame.midY, offset, accuracy: 1)
        for count in 3...6 {
            XCTAssertTrue(logButton.wait(for: \.isEnabled, toEqual: true, timeout: 3))
            logButton.doubleTap()
            see("\(count) of 6 sets logged")
            if count < 6 { XCTAssertEqual(logButton.frame.midY, resumed, accuracy: 1) }
        }
        XCTAssertTrue(app.buttons["Finish workout"].waitForExistence(timeout: 3))
    }
}

extension TrainingCase {
    fileprivate func openOrder(file: StaticString = #filePath, line: UInt = #line) {
        let order = app.buttons["workout.order"]
        for _ in 0..<4 where !order.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(order.isHittable, file: file, line: line)
        if order.value as? String == "Collapsed" { order.tap() }
        XCTAssertEqual(order.value as? String, "Expanded", file: file, line: line)
    }

    // The workout order follows the timer controls. Bring its lazy rows
    // into view, then return to the same logging position for double taps.
    fileprivate func seeLog(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let inspectOrder = label.hasSuffix(" logged") || label.contains(" \u{00B7} Set ")
        if inspectOrder { openOrder(file: file, line: line) }
        let row = app.staticTexts[label].firstMatch
        var swipes = 0
        // Guides and equipment controls can put the order several screens below Log.
        while swipes < 4 && !row.exists {
            app.swipeUp(velocity: .slow)
            swipes += 1
        }
        see(label, file: file, line: line)
        for _ in 0..<swipes { app.swipeDown() }
        if inspectOrder { app.swipeDown() }
    }

    fileprivate func see(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let text = app.staticTexts[label].firstMatch
        XCTAssertTrue(text.exists || text.waitForExistence(timeout: 5), label, file: file, line: line)
    }
    fileprivate func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[label].firstMatch
        // The home indicator takes the taps on a button behind it.
        if !button.settlesOnScreen() || button.frame.midY > app.frame.maxY - 34 { app.swipeUp() }
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 5), label, file: file, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 3))
        app.letAlertOpen()
        button.tap()
    }
    fileprivate func enter(_ label: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = app.textFields[label].firstMatch
        XCTAssertTrue(field.exists || field.waitForExistence(timeout: 5), label, file: file, line: line)
        field.focus()
        field.typeText(text)
    }
    fileprivate func checkGuard() {
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    fileprivate func replace(_ label: String, from old: String, with text: String) {
        let field = app.textFields[label]
        XCTAssertTrue(field.exists || field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, old)
        if label == "actual.weight" || label == "actual.reps" {
            field.tap()
            field.typeText(text)
        } else {
            field.focus(atEnd: true)
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + text)
        }
        field.expectText(text)
    }
}

extension TrainingTests {
    func testGoalPickerZeroRepsAndCorrectedFinish() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
        app.launchArguments = ["-checkOfflineLaunch"]
        app.launch()
        checkGuard()
        tap("workout.newProgram")
        enter("Program name", "Progression")
        tap("Next: edit program")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Pull")
        tap("Save day")
        tap("Add exercise to Pull")
        enter("Exercise name", "Row")
        enter("Starting weight", "20")
        tap("Done")
        tap("Save exercise")
        see("Set 1 · 20 lb × 12")
        tap("Set manual goal")
        replace("goal.weight", from: "20", with: "25")
        replace("goal.reps", from: "12", with: "10")
        tap("Done")
        let future = app.switches["Apply to future weeks"]
        // The accessibility element spans the whole row. Tap the switch on the trailing edge.
        future.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(future.value as? String, "1")
        tap("Save goal")
        see("Set 1 · 25 lb × 10 · Manual")
        tap("Set manual goal")
        checkGoal(weight: "25", reps: "10", future: true)
        tap("goal.set")
        tap("Set 2 · 20 lb × 12")
        checkGoal(weight: "20", reps: "12", future: false)
        tap("goal.set")
        tap("Set 1 · 25 lb × 10 · Manual")
        checkGoal(weight: "25", reps: "10", future: true)
        replace("goal.reps", from: "10", with: "0")
        XCTAssertFalse(app.buttons["Save goal"].isEnabled)
        replace("goal.reps", from: "0", with: "9")
        tap("Save goal")
        see("Set 1 · 25 lb × 9 · Manual")
        tap("Start Pull")
        enter("actual.reps", "0")
        tap("Done")
        tap("workout.log")
        seeLog("25 lb × 0 logged")
        tap("workout.log")
        see("2 of 3 sets logged")
        tap("workout.log")
        see("3 of 3 sets logged")
        app.terminate()

        // Reopen eight days later with a test clock scoped to this database.
        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800691200000"
        app.launch()
        checkGuard()
        seeLog("25 lb × 0 logged")
        tap("Finish workout")
        enter("Active minutes", "10081")
        app.textFields["Active minutes"].firstMatch.expectText("10081")
        XCTAssertFalse(app.buttons["Save and finish"].isEnabled)
        tap("Cancel")
        see("3 of 3 sets logged")
        XCTAssertTrue(app.buttons["Undo last set"].exists)
        tap("Finish workout")
        enter("Active minutes", "45")
        tap("Save and finish")
        see("Week 2 of 6")
        app.expandWorkoutDay()
        see("Set 1 · 25 lb × 9")
        app.terminate()
        app.launch()
        see("Week 2 of 6")
        XCTAssertFalse(app.buttons["Finish workout"].exists)
    }

    private func checkGoal(weight: String, reps: String, future: Bool) {
        XCTAssertEqual(app.textFields["goal.weight"].value as? String, weight)
        XCTAssertEqual(app.textFields["goal.reps"].value as? String, reps)
        XCTAssertEqual(app.switches["Apply to future weeks"].value as? String, future ? "1" : "0")
    }
}

extension TrainingCase {
    fileprivate func launch(minutes: Int64, flags: [String] = []) {
        let start: Int64 = 1_778_594_400_000
        app.launchEnvironment["WORKOUT_TEST_NOW"] = String(start + minutes * 60_000)
        app.launchArguments = ["-checkOfflineLaunch"] + flags
        app.launch()
        checkGuard()
    }

    fileprivate func startTimedWorkout() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        createPullWorkout()
        see("Active 0:00")
    }

    fileprivate func createPullWorkout(shortRest: Bool = false) {
        tap("workout.newProgram")
        enter("Program name", "Timing")
        tap("Next: edit program")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Pull")
        tap("Save day")
        tap("Add exercise to Pull")
        enter("Exercise name", "Row")
        enter("Starting weight", "20")
        tap("Done")
        if shortRest {
            replace("exercise.rest", from: "90", with: "3")
            tap("Done")
        }
        tap("Save exercise")
        tap("Start Pull")
    }
}

extension TrainingTests {
    func testForegroundExpiryThenRelaunchWithEarlierClock() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-checkOfflineLaunch"]
        app.launch()
        checkGuard()
        createPullWorkout(shortRest: true)
        let earlier = Int64(Date.now.timeIntervalSince1970 * 1000) - 60_000
        tap("workout.log")
        see("1 of 3 sets logged")
        see("Rest complete")
        if !app.buttons["Dismiss rest"].exists { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(app.buttons["Dismiss rest"].wait(for: \.isEnabled, toEqual: true, timeout: 5))
        app.terminate()
        app.launchEnvironment["WORKOUT_TEST_NOW"] = String(earlier)
        app.launch()
        checkGuard()
        see("Rest complete")
        see("1 of 3 sets logged")
        XCTAssertFalse(app.buttons["Finish workout"].exists)
    }

    func testDeliveredRestAndRewoundPausedFinishAcrossRelaunch() {
        startTimedWorkout()
        tap("workout.log")
        see("Rest 1:30")
        app.terminate()

        // The OS already delivered this rest, but the clock now shows
        // a time 30 seconds before its deadline.
        launch(minutes: 1, flags: ["-testDeliveredRest"])
        see("Rest complete")
        if !app.buttons["Dismiss rest"].exists { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(app.buttons["Dismiss rest"].wait(for: \.isEnabled, toEqual: true, timeout: 5))
        app.terminate()
        launch(minutes: 1)
        see("Rest complete")
        tap("workout.log")
        see("Rest 1:30")
        tap("workout.log")
        see("3 of 3 sets logged")
        app.terminate()
        launch(minutes: 3)
        tap("Pause workout")
        see("Paused at 3:00")
        app.terminate()

        launch(minutes: 2)
        tap("Finish workout")
        see("The clock moved back during your pause. Enter your training time to use the finish tap as the end.")
        tap("Cancel")
        see("Paused at 3:00")
        app.terminate()
        launch(minutes: 2, flags: ["-failFirstCorrection"])
        see("3 of 3 sets logged")
        tap("Finish workout")
        enter("Active minutes", "3")
        tap("Save and finish")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        see("Week 2 of 6")
        app.terminate()
        launch(minutes: 3)
        see("Week 2 of 6")
        XCTAssertFalse(app.buttons["Finish workout"].exists)
    }

    func testAdjustRestAcrossPauseAndRelaunch() {
        startTimedWorkout()
        tap("workout.log")
        see("Rest 1:30")
        tap("rest.more")
        see("Rest 1:45")
        app.terminate()
        launch(minutes: 1)
        see("Rest 0:45")
        // The countdown stays on screen when the header scrolls away.
        let pinned = app.staticTexts["rest.pinned"]
        XCTAssertFalse(pinned.exists)
        app.swipeUp()
        XCTAssertTrue(pinned.waitForExistence(timeout: 4))
        XCTAssertEqual(pinned.label, "Rest 0:45")
        for _ in 0..<4 where pinned.exists { app.swipeDown() }
        XCTAssertTrue(pinned.waitForNonExistence(timeout: 4))
        tap("rest.less")
        see("Rest 0:30")
        tap("Pause workout")
        see("Paused at 1:00")
        XCTAssertTrue(app.buttons["rest.more"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["rest.less"].exists)
        app.swipeDown()
        tap("Resume workout")
        tap("rest.less")
        see("Rest 0:15")
        // Less than 15 seconds can't be left over: the rest ends now.
        tap("rest.less")
        see("Rest complete")
        XCTAssertTrue(app.buttons["rest.less"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Dismiss rest"].exists)
        app.terminate()
        launch(minutes: 1)
        see("Rest complete")
        XCTAssertFalse(app.buttons["rest.more"].exists)
    }

    func testPauseRestFailureBackgroundAndProcessRelaunch() {
        startTimedWorkout()
        app.terminate()

        launch(minutes: 2)
        tap("workout.log")
        see("Rest 1:30")
        tap("Enable rest alerts")
        see("Rest alerts are off in Settings. The timer still works here.")
        app.terminate()

        launch(minutes: 3, flags: ["-failFirstPause"])
        see("Active 3:00")
        see("Rest 0:30")
        tap("Pause workout")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        see("Active 3:00")
        tap("Retry")
        see("Paused at 3:00")
        XCTAssertFalse(app.buttons["workout.log"].isEnabled)
        XCTAssertFalse(app.buttons["workout.skip"].isEnabled)
        XCUIDevice.shared.press(.home)
        app.activate()
        see("Paused at 3:00")
        app.terminate()

        launch(minutes: 5)
        see("Paused at 3:00")
        see("Rest 0:30")
        tap("Enable rest alerts")
        see("Rest alerts are off in Settings. The timer still works here.")
        app.swipeDown()
        tap("Resume workout")
        see("Active 3:00")
        see("Rest 0:30")
        app.terminate()

        launch(minutes: 10)
        see("Active 8:00")
        see("Rest complete")
        see("1 of 3 sets logged")
        XCTAssertFalse(app.buttons["Finish workout"].exists)
        app.terminate()
        launch(minutes: 5)
        see("Rest complete")
        app.terminate()
        launch(minutes: 10)
        see("Rest complete")
        tap("Dismiss rest")
        app.swipeDown()
        XCTAssertFalse(app.staticTexts["Rest complete"].exists)
        tap("workout.skip")
        see("Rest 1:30")
        tap("Undo last set")
        see("1 of 3 sets logged")
        XCTAssertFalse(app.buttons["Dismiss rest"].exists)
        tap("workout.log")
        see("2 of 3 sets logged")
        tap("Dismiss rest")
        app.terminate()

        launch(minutes: 10)
        XCTAssertFalse(app.buttons["Dismiss rest"].exists)
        tap("workout.log")
        see("3 of 3 sets logged")
        see("Active 8:00")
        XCTAssertFalse(app.buttons["Dismiss rest"].exists)
        tap("Finish workout")
        see("Week 2 of 6")
        app.terminate()
        launch(minutes: 10)
        see("Week 2 of 6")
        XCTAssertFalse(app.buttons["Resume workout"].exists)
    }
}

extension TrainingTests {
    private func openSwap() {
        tap("workout.swap")
        enter("Replacement name", "Pulldown")
        enter("swap.weight", "15")
        tap("Done")
        tap("Save swap")
    }

    private func askToDiscard() {
        tap("Workout options")
        tap("Discard workout")
        XCTAssertTrue(app.alerts["Discard this workout?"].waitForExistence(timeout: 4))
    }

    func testSwapGiveBackRetryAndDiscard() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0, flags: ["-failFirstSwap"])
        createPullWorkout()
        tap("workout.log")
        see("1 of 3 sets logged")
        tap("workout.swap")
        enter("Replacement name", "Cancel me")
        tap("Cancel")
        see("Set 2 · 20 lb × 12")
        openSwap()
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["Replacement name"].value as? String, "Pulldown")
        tap("Retry")
        see("Set 1 · 15 lb × 12")
        seeLog("For Row · 2 open")
        see("Rest 1:30")
        XCTAssertFalse(app.buttons["Undo last set"].exists)
        app.terminate()
        launch(minutes: 1)
        see("Rest 0:30")
        tap("Give back")
        app.swipeDown()
        see("Set 2 · 20 lb × 12")
        if !app.staticTexts["1 of 3 sets logged"].exists { app.swipeDown() }
        see("1 of 3 sets logged")
        openSwap()
        see("Pulldown")
        tap("workout.log")
        see("2 of 3 sets logged")
        if !app.staticTexts["For Row · 1 open"].exists { app.swipeUp(velocity: .slow) }
        see("For Row · 1 open")
        XCTAssertFalse(app.buttons["Give back"].exists)
        app.terminate()
        launch(minutes: 2, flags: ["-failFirstDiscard"])
        see("2 of 3 sets logged")
        seeLog("For Row · 1 open")
        tap("workout.log")
        see("3 of 3 sets logged")
        seeLog("20 lb × 12 logged")
        seeLog("15 lb × 12 logged")
        tap("Finish workout")
        see("Week 2 of 6")
        tap("Start Pull")
        see("0 of 3 sets logged")
        see("Set 1 · 25 lb × 12")
        tap("Workout options")
        tap("Workout note")
        enter("Workout note", "New note")
        tap("Save note")
        see("New note")
        tap("Workout options")
        tap("Add exercise for today")
        enter("Exercise name", "Curl")
        enter("Starting weight", "10")
        tap("Done")
        tap("Save exercise")
        see("0 of 6 sets logged")
        tap("workout.log")
        askToDiscard()
        tap("Keep workout")
        see("1 of 6 sets logged")
        see("Rest 1:30")
        askToDiscard()
        tap("Discard")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        see("1 of 6 sets logged")
        tap("Retry")
        see("Week 2 of 6")
        app.terminate()
        launch(minutes: 3)
        see("Week 2 of 6")
        app.expandWorkoutDay()
        XCTAssertFalse(app.staticTexts["Curl"].exists)
        tap("Start Pull")
        see("0 of 3 sets logged")
        see("Set 1 · 25 lb × 12")
        see("No rest")
        XCTAssertFalse(app.staticTexts["New note"].exists)
        XCTAssertFalse(app.buttons["Undo last set"].exists)
    }

    func testDiscardOneOffAfterRelaunch() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.oneOff")
        enter("Workout name (optional)", "Hotel gym")
        tap("Start blank workout")
        tap("Add exercise for today")
        enter("Exercise name", "Curl")
        enter("Starting weight", "10")
        tap("Done")
        tap("Save exercise")
        see("Curl")
        tap("workout.log")
        see("1 of 3 sets logged")
        app.terminate()
        launch(minutes: 1)
        see("1 of 3 sets logged")
        tap("Pause workout")
        askToDiscard()
        tap("Discard")
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 5))
        app.terminate()
        launch(minutes: 2)
        tap("workout.oneOff")
        XCTAssertTrue(app.buttons["Start blank workout"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Hotel gym")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Start like an earlier workout")).firstMatch.exists)
        tap("Cancel")
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 5))
    }
}

extension TrainingCase {
    fileprivate func addStrengthExercise(_ name: String, weight: String) {
        enter("Exercise name", name)
        enter("Starting weight", weight)
        tap("Done")
        tap("Save exercise")
    }
}

extension TrainingTests {
    func testQuickSwapKeepsSupersetRounds() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.newProgram")
        enter("Program name", "Strength")
        tap("Next: edit program")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Upper")
        tap("Save day")
        tap("Add exercise to Upper")
        addStrengthExercise("Press", weight: "20")
        tap("Add exercise to Upper")
        addStrengthExercise("Row", weight: "10")
        tap("Superset with next")
        tap("Start Upper")
        tap("workout.log")
        see("Set 1 · 10 lb × 12")
        tap("workout.log")
        see("Rest 1:30")
        openSwap()
        seeLog("For Press · 2 open")
        see("Set 1 · 15 lb × 12")
        tap("workout.log")
        see("Set 2 · 10 lb × 12")
        see("No rest")
        app.terminate()
        launch(minutes: 1)
        see("A3 · Row")
        see("Set 2 · 10 lb × 12")
        tap("Undo last set")
        see("Set 1 · 15 lb × 12")
        tap("workout.log")
        see("Set 2 · 10 lb × 12")
        tap("workout.skip")
        see("Rest 1:30")
        see("Set 2 · 15 lb × 12")
        tap("workout.log")
        see("Set 3 · 10 lb × 12")
        see("No rest")
        tap("workout.log")
        see("6 of 6 sets logged")
        see("No rest")
        tap("Finish workout")
        see("Week 2 of 6")
        app.expandWorkoutDay()
        tap("Unlink superset")
        see("Press")
        see("Row")
        tap("Superset with next")
        see("A1 · Press")
        see("A2 · Row")
    }

    func testLinkVisibleOneOffPairAndRepeat() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.oneOff")
        enter("Workout name (optional)", "Hotel")
        tap("Start blank workout")
        tap("Add exercise for today")
        addStrengthExercise("Press", weight: "20")
        tap("Workout options")
        tap("Add exercise for today")
        addStrengthExercise("Row", weight: "10")
        see("0 of 6 sets logged")
        for _ in 1...3 { tap("workout.log") }
        see("Set 1 · 10 lb × 12")
        openSwap()
        seeLog("For Row · 3 open")
        tap("Link Press and Pulldown")
        let unlink = app.buttons["Unlink Press and Pulldown"]
        XCTAssertTrue(unlink.waitForExistence(timeout: 5))
        tap("Unlink Press and Pulldown")
        tap("Link Press and Pulldown")
        XCTAssertTrue(unlink.waitForExistence(timeout: 5))
        app.terminate()
        launch(minutes: 1)
        see("A2 · Pulldown")
        for _ in 1...3 { tap("workout.log") }
        tap("Finish workout")
        tap("workout.oneOff")
        let previous = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Hotel")).firstMatch
        XCTAssertTrue(previous.waitForExistence(timeout: 5))
        previous.tap()
        see("0 of 6 sets logged")
        see("A1 · Press")
        tap("workout.log")
        see("No rest")
        see("A2 · Pulldown")
        see("Set 1 · 15 lb × 12")
    }
}

final class HistoryTrainingTests: TrainingCase {
    private func launchHistory(at instant: Int64, flags: [String] = []) {
        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
        app.launchEnvironment["WORKOUT_TEST_NOW"] = String(instant)
        app.launchArguments = ["-checkOfflineLaunch"] + flags
        app.launch()
        checkGuard()
    }

    private func finishEarly() {
        tap("Workout options")
        tap("Finish early")
        XCTAssertTrue(app.alerts["Finish early?"].waitForExistence(timeout: 4))
    }

    private func checkWorkout(_ duration: String) {
        let edit = app.buttons["Edit Pull"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        let label = NSPredicate(format: "label == %@ AND value == %@", "Edit Pull", "Timing · Week 1, \(duration)")
        XCTAssertTrue(app.buttons.matching(label).firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "Edit Pull").count, 1)
    }

    func testFinishEarlyEditAndDeleteAcrossMidnight() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        let end: Int64 = 1_793_420_100_000
        launchHistory(at: 1_793_418_000_000)
        createPullWorkout()
        tap("workout.log")
        see("Rest 1:30")
        finishEarly()
        tap("Keep training")
        see("1 of 3 sets logged")
        app.terminate()

        launchHistory(at: end, flags: ["-failFirstFinish"])
        see("Rest complete")
        finishEarly()
        tap("Finish and skip")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        see("1 of 3 sets logged")
        tap("Retry")
        see("Week 2 of 6")
        app.terminate()

        launchHistory(at: end, flags: ["-failFirstHistory"])
        tap("tab.calendar")
        see("1 workout this month")
        checkWorkout("35:00")
        tap("Edit Pull")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        replace("history.minutes", from: "35", with: "36")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        tap("Cancel")
        checkWorkout("35:00")
        tap("Edit Pull")
        replace("history.minutes", from: "35", with: "20")
        tap("Done")
        tap("Save")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        checkWorkout("20:00")
        app.terminate()

        launchHistory(at: end, flags: ["-failFirstHistory"])
        tap("tab.calendar")
        checkWorkout("20:00")
        tap("Edit Pull")
        tap("Delete workout")
        tap("Keep workout")
        tap("Delete workout")
        tap("Delete")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        see("No workouts")
        app.terminate()

        launchHistory(at: end)
        see("Week 2 of 6")
        tap("tab.calendar")
        see("No workouts")
        tap("calendar.2026-10-30")
        see("1 set logged")
        XCTAssertFalse(app.buttons["Edit Pull"].exists)
    }

    func testFinishEarlyThroughDaylightSavingChanges() {
        continueAfterFailure = false
        for (start, end, day, time) in [
            (1_772_951_400_000 as Int64, 1_772_955_000_000 as Int64, "2026-3-8", "1:00:00"),
            (1_793_508_600_000, 1_793_514_000_000, "2026-11-1", "1:30:00")
        ] {
            app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
            launchHistory(at: start)
            createPullWorkout()
            see("0 of 3 sets logged")
            app.terminate()
            launchHistory(at: end)
            finishEarly()
            tap("Finish and skip")
            see("Week 2 of 6")
            app.terminate()
            launchHistory(at: end)
            tap("tab.calendar")
            tap("calendar.\(day)")
            checkWorkout(time)
            app.terminate()
        }
    }
}

extension HistoryTrainingTests {
    func testHistoryPickerKeepsOpeningZoneAcrossMidnight() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        let start: Int64 = 1_793_333_400_000 // Oct 30, 00:10 in New York
        let end: Int64 = 1_793_420_100_000   // Oct 31, 00:15
        let moved: Int64 = 1_793_333_700_000 // Oct 30, 00:15
        let east = "America/New_York", west = "America/Los_Angeles"
        let flags = ["-testPickerZone", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        let probe = app.buttons["history.zone"]
        let picker = app.cells.containing(.staticText, identifier: "Ended").datePickers.firstMatch

        func checkZone(_ history: String, binding: Int64, saved: Int64, line: UInt = #line) {
            let expected = "\(history) \(east) \(east) \(binding) \(start) \(saved)"
            XCTAssertTrue(probe.waitForExistence(timeout: 5), line: line)
            XCTAssertEqual(probe.value as? String, expected, line: line)
        }

        func checkMove(from: Int, to: Int, line: UInt = #line) {
            let old = app.buttons["calendar.2026-10-\(from)"]
            let new = app.buttons["calendar.2026-10-\(to)"]
            let moved = NSPredicate(format: "identifier == %@ AND value == '1 workout'", "calendar.2026-10-\(to)")
            XCTAssertTrue(app.buttons.matching(moved).firstMatch.waitForExistence(timeout: 5), line: line)
            XCTAssertEqual(old.value as? String, "0 workouts", line: line)
            old.tap()
            see("No workouts")
            new.tap()
        }

        launchHistory(at: start)
        createPullWorkout()
        see("0 of 3 sets logged")
        app.terminate()
        launchHistory(at: end, flags: flags)
        finishEarly()
        tap("Finish and skip")
        see("Week 2 of 6")
        tap("tab.calendar")
        checkWorkout("24:05:00")
        XCTAssertEqual(app.buttons["calendar.2026-10-31"].value as? String, "1 workout")
        XCTAssertEqual(app.buttons["calendar.2026-10-30"].value as? String, "0 workouts")
        tap("Edit Pull")
        checkZone(east, binding: end, saved: end)
        probe.tap()
        checkZone(west, binding: end, saved: end)

        // Select a real date in the compact Ended picker's popover.
        picker.buttons["Oct 31, 2026"].tap()
        let friday = app.datePickers.buttons["Friday, October 30"]
        XCTAssertTrue(friday.waitForExistence(timeout: 5))
        friday.tap()
        if app.buttons["PopoverDismissRegion"].exists { app.buttons["PopoverDismissRegion"].tap() }
        checkZone(west, binding: moved, saved: end)
        XCTAssertTrue(picker.buttons["Oct 30, 2026"].exists)
        XCTAssertEqual(app.textFields["history.minutes"].value as? String, "5")
        tap("Save")

        // History follows Los Angeles immediately. The same instants there
        // are Oct 29, 21:10–21:15. Reopen in New York to check both dates.
        checkMove(from: 30, to: 29)
        checkWorkout("5:00")
        app.terminate()
        launchHistory(at: end, flags: flags)
        tap("tab.calendar")
        checkMove(from: 31, to: 30)
        checkWorkout("5:00")
        tap("Edit Pull")
        checkZone(east, binding: moved, saved: moved)
        XCTAssertTrue(picker.buttons["Oct 30, 2026"].exists)
        XCTAssertEqual(app.textFields["history.minutes"].value as? String, "5")
    }
}

extension HistoryTrainingTests {
    func testMetricChangeAfterReadRefreshesAndAllowsExitAcrossReopen() {
        startTimedWorkout()
        tap("workout.log")
        see("1 of 3 sets logged")
        app.terminate()
        // Tap before the 90-second rest expiry triggers another read.
        launch(minutes: 1, flags: ["-testMetricChangeAfterRead"])
        tap("workout.log")
        let changed = app.alerts["Workout changed"]
        XCTAssertTrue(changed.waitForExistence(timeout: 5))
        changed.buttons["OK"].tap()
        see("1 of 3 sets logged")
        XCTAssertFalse(app.textFields["actual.weight"].exists)
        XCTAssertTrue(app.textFields["interval.actualRounds"].waitForExistence(timeout: 5))
        app.terminate()
        launch(minutes: 3)
        see("1 of 3 sets logged")
        finishEarly()
        tap("Finish and skip")
        see("Week 2 of 6")
        XCTAssertTrue(app.buttons["Start Pull"].exists)
        tap("tab.calendar")
        checkWorkout("3:00")
    }
}

extension HistoryTrainingTests {
    private func addRepsOnly(perSide: Bool = false) {
        app.pick("Reps only")
        XCTAssertFalse(app.textFields["Starting weight"].exists)
        enter("Exercise name", "Push-up")
        tap("Done")
        if perSide {
            let side = app.switches["Reps per side"].firstMatch
            side.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            XCTAssertEqual(side.value as? String, "1")
        }
        tap("Save exercise")
    }

    func testMixedRepsOnlyRetryUndoAndHistory() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0, flags: ["-failFirstLog"])
        tap("workout.newProgram")
        enter("Program name", "Mixed")
        tap("Next: edit program")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Upper")
        tap("Save day")
        tap("Add exercise to Upper")
        addRepsOnly()
        see("Set 1 · 15 reps")
        tap("Set manual goal")
        XCTAssertFalse(app.textFields["goal.weight"].exists)
        replace("goal.reps", from: "15", with: "10")
        tap("Done")
        tap("Save goal")
        see("Set 1 · 10 reps · Manual")
        tap("Add exercise to Upper")
        addStrengthExercise("Row", weight: "20")
        tap("Superset with next")
        tap("Start Upper")
        see("A1 · Push-up")
        XCTAssertFalse(app.textFields["actual.weight"].exists)
        enter("actual.reps", "0")
        tap("Done")
        tap("workout.log")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        see("0 of 6 sets logged")
        tap("Retry")
        see("A2 · Row")
        see("No rest")
        seeLog("0 reps logged")
        XCTAssertTrue(app.textFields["actual.weight"].exists)
        tap("workout.log")
        see("Rest 1:30")
        app.terminate()
        launch(minutes: 1)
        see("2 of 6 sets logged")
        see("A1 · Push-up")
        tap("Undo last set")
        see("A2 · Row")
        tap("workout.log")
        see("Set 2 · 15 reps")
        tap("workout.skip")
        tap("workout.log")
        see("A1 · Push-up")
        tap("workout.log")
        tap("workout.log")
        see("6 of 6 sets logged")
        tap("Finish workout")
        see("Week 2 of 6")
        app.terminate()
        launch(minutes: 2)
        app.expandWorkoutDay()
        tap("Set manual goal")
        tap("Last · 15 reps")
        replace("goal.reps", from: "15", with: "0")
        tap("Done")
        tap("Save goal")
        see("Set 1 · 0 reps · Manual")
        tap("Set manual goal")
        tap("Reset to generated")
        see("Set 1 · 15 reps")
        tap("tab.progress")
        tap("muscles.history")
        see("Exercise history · All dates")
        see("Best · 15 reps")
    }

    func testRepsOnlyOneOffAndRepeat() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.oneOff")
        enter("Workout name (optional)", "Park")
        tap("Start blank workout")
        tap("Add exercise for today")
        addRepsOnly()
        see("Set 1 · 15 reps")
        for _ in 1...3 { tap("workout.log") }
        tap("Finish workout")
        app.terminate()
        launch(minutes: 1)
        tap("workout.oneOff")
        let repeatButton = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Park")).firstMatch
        XCTAssertTrue(repeatButton.waitForExistence(timeout: 5))
        repeatButton.tap()
        see("0 of 3 sets logged")
        see("Set 1 · 15 reps")
        XCTAssertFalse(app.textFields["actual.weight"].exists)
        tap("workout.log")
        seeLog("15 reps logged")
    }
}

extension HistoryTrainingTests {
    func testRepsOnlySharedHistoryFillsRepsWithoutWeight() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        addStrengthExercise("Push-up", weight: "5")
        enter("actual.reps", "80")
        tap("Done")
        tap("workout.log")
        tap("workout.skip")
        tap("workout.skip")
        tap("Finish workout")
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 5))
        app.terminate()
        launch(minutes: 1)
        tap("workout.newProgram")
        enter("Program name", "Bodyweight")
        tap("Next: edit program")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Upper")
        tap("Save day")
        tap("Add exercise to Upper")
        addRepsOnly(perSide: true)
        tap("Start Upper")
        enter("actual.reps", "8")
        tap("Done")
        tap("workout.log")
        tap("workout.skip")
        tap("workout.skip")
        tap("Finish workout")
        see("Week 2 of 6")
        app.expandWorkoutDay()
        tap("Set manual goal")
        see("Shared history · Includes other ways of logging this exercise")
        XCTAssertTrue(app.buttons["Last · 8 reps"].exists)
        XCTAssertEqual(app.textFields["goal.reps"].label, "Goal reps per side")
        XCTAssertFalse(app.buttons["Best · 80 reps per side"].exists)
        tap("Best · 80 reps")
        XCTAssertFalse(app.textFields["goal.weight"].exists)
        tap("Save goal")
        see("Set 1 · 80 reps / side · Manual")
        app.terminate()
        launch(minutes: 2)
        tap("Start Upper")
        XCTAssertFalse(app.textFields["actual.weight"].exists)
        tap("workout.log")
        seeLog("80 reps / side logged")
    }
}

final class TimerTrainingTests: TrainingCase {
    func testTimedSetStopFillRetryUndoAndRelaunch() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0, flags: ["-failFirstLog", "-testSetClock"])
        tap("workout.timers")
        tap("Off")
        tap("timers.back")
        tap("workout.newProgram")
        enter("Program name", "Timed")
        tap("Next: edit program")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Core")
        tap("Save day")
        tap("Add exercise to Core")
        app.pick("Time")
        enter("Exercise name", "Hold")
        tap("Done")
        let side = app.switches["Seconds per side"].firstMatch
        side.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(side.value as? String, "1")
        tap("Save exercise")
        see("Set 1 · 45 seconds per side")
        tap("Set manual goal")
        replace("goal.seconds", from: "45", with: "1")
        tap("Done")
        tap("Save goal")
        tap("Start Core")
        see("Set 1 · 1 second per side · Manual")
        XCTAssertFalse(app.textFields["actual.reps"].exists)
        XCTAssertFalse(app.textFields["actual.weight"].exists)
        tap("Start timer")
        tap("Pause workout")
        see("Goal reached")
        see("0 of 3 sets logged")
        XCTAssertFalse(app.buttons["workout.log"].isEnabled)
        tap("Stop timer")
        let field = app.textFields["actual.seconds"]
        let stopped = field.value as? String ?? ""
        XCTAssertEqual(stopped, "7", "The stopped time must replace the one-second goal")
        tap("Resume workout")
        see("0 of 3 sets logged")
        tap("workout.log")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        see("1 of 3 sets logged")
        // Rest controls insert rows above workout order. Scroll after the
        // transition instead of querying a label as it leaves the viewport.
        see("Rest 1:30")
        seeLog("7 seconds per side logged")
        tap("Start timer")
        app.terminate()
        launch(minutes: 1, flags: ["-testSetClock", "-testSetCountdown"])
        see("1 of 3 sets logged")
        XCTAssertTrue(app.buttons["Start timer"].exists)
        XCTAssertEqual(field.value as? String, "45")
        seeLog("7 seconds per side logged")
        replace("actual.seconds", from: "45", with: "23.5")
        tap("Done")
        tap("Start timer")
        tap("Cancel countdown")
        XCTAssertEqual(field.value as? String, "23.5")
        see("1 of 3 sets logged")
        tap("Undo last set")
        see("0 of 3 sets logged")
        tap("Subtract five seconds")
        XCTAssertEqual(field.value as? String, "0")
        tap("workout.log")
        see("Rest 1:30")
        seeLog("0 seconds per side logged")
        tap("workout.skip")
        tap("workout.log")
        tap("Finish workout")
        app.terminate()
        launch(minutes: 2)
        app.expandWorkoutDay()
        tap("Set manual goal")
        tap("Last · 45 seconds")
        XCTAssertEqual(app.textFields["goal.seconds"].value as? String, "45")
        tap("Cancel")
        tap("tab.progress")
        tap("muscles.history")
        see("Best · 45 seconds per side")
    }
}

extension TimerTrainingTests {
    func testTimedSetHistoryKeepsBilateralSuggestionNeutralForPerSideGoal() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        app.pick("Time")
        enter("Exercise name", "Hold")
        tap("Done")
        XCTAssertEqual(app.switches["Seconds per side"].firstMatch.value as? String, "0")
        tap("Save exercise")
        see("Set 1 · 45 seconds")
        replace("actual.seconds", from: "45", with: "60")
        tap("Done")
        tap("Start timer")
        XCTAssertTrue(app.buttons["Stop timer"].waitForExistence(timeout: 10))
        tap("workout.log")
        see("1 of 3 sets logged")
        XCTAssertTrue(app.buttons["Start timer"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Stop timer"].exists)
        XCTAssertEqual(app.textFields["actual.seconds"].value as? String, "45")
        tap("workout.skip")
        tap("workout.skip")
        tap("Finish workout")
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 5))
        app.terminate()
        launch(minutes: 1)
        tap("workout.newProgram")
        enter("Program name", "Balance")
        tap("Next: edit program")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Core")
        tap("Save day")
        tap("Add exercise to Core")
        app.pick("Time")
        enter("Exercise name", "Hold")
        tap("Done")
        let side = app.switches["Seconds per side"].firstMatch
        side.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(side.value as? String, "1")
        tap("Save exercise")
        tap("Set manual goal")
        XCTAssertEqual(app.textFields["goal.seconds"].label, "Goal seconds per side")
        XCTAssertTrue(app.buttons["Last · 60 seconds"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Last · 60 seconds per side"].exists)
        tap("Last · 60 seconds")
        tap("Save goal")
        see("Set 1 · 60 seconds per side · Manual")
        tap("Start Core")
        XCTAssertEqual(app.textFields["actual.seconds"].label, "Actual seconds per side")
    }
}

extension TimerTrainingTests {
    func testTimedSetStaleLastSetRefreshesDraft() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        app.pick("Time")
        enter("Exercise name", "Hold")
        tap("Done")
        tap("exercise.lastSet")
        tap("To failure")
        tap("Save exercise")
        tap("workout.log")
        see("1 of 3 sets logged")
        app.terminate()
        launch(minutes: 1, flags: ["-testLastSetChangeAfterRead"])
        see("1 of 3 sets logged")
        XCTAssertFalse(app.staticTexts["To failure"].exists)
        tap("Add five seconds")
        XCTAssertEqual(app.textFields["actual.seconds"].value as? String, "50")
        tap("Start timer")
        tap("workout.log")
        let changed = app.alerts["Workout changed"]
        XCTAssertTrue(changed.waitForExistence(timeout: 5))
        changed.buttons["OK"].tap()
        see("1 of 2 sets logged")
        see("To failure")
        XCTAssertTrue(app.buttons["Start timer"].exists)
        XCTAssertEqual(app.textFields["actual.seconds"].value as? String, "45")
        tap("workout.log")
        // The exercise still prescribes three sets. Normal post-log
        // regeneration can now fill the missing third slot.
        see("2 of 3 sets logged")
        see("Set 3 · 45 seconds")
    }
}

extension TrainingCase {
    fileprivate func startIntervalOneOff(_ name: String, liveClock: Bool = false) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        if liveClock {
            app.launchArguments = ["-checkOfflineLaunch"]
            app.launch()
            checkGuard()
        } else {
            launch(minutes: 0)
        }
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        app.pick("Timer")
        enter("Exercise name", name)
        tap("Done")
        XCTAssertFalse(app.textFields["Starting weight"].exists)
    }
}

extension TimerTrainingTests {
    func testIntervalAMRAPCountRelaunchFillRetryAndHistory() {
        startIntervalOneOff("Kettlebell AMRAP")
        tap("Add block")
        XCTAssertTrue(app.buttons["AMRAP"].waitForExistence(timeout: 4))
        tap("AMRAP")
        tap("Remove Block 1")
        replace("Block 1 time", from: "10:00", with: "8:00")
        tap("Done")
        tap("Save exercise")
        see("Set 1 · AMRAP 8 min")
        tap("interval.countdown")
        XCTAssertTrue(app.buttons["Off"].waitForExistence(timeout: 4))
        tap("Off")
        tap("Start timer")
        see("AMRAP")
        for _ in 1...4 { tap("+1 round") }
        tap("One round less")
        see("3 rounds")
        app.terminate()
        launch(minutes: 8, flags: ["-failFirstLog"])
        see("Timer complete")
        see("3 rounds")
        tap("Use result")
        see("0 of 1 sets logged")
        XCTAssertEqual(app.textFields["interval.actualRounds"].value as? String, "3")
        tap("Increase extra reps")
        tap("Increase extra reps")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "A button beside the field started editing")
        tap("Workout options")
        tap("Workout note")
        enter("Workout note", "Last round")
        tap("Save note")
        see("Last round")
        XCTAssertEqual(app.textFields["interval.actualReps"].value as? String, "2")
        tap("Log set")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        see("1 of 1 sets logged")
        seeLog("3 rounds + 2 reps logged")
        tap("Finish workout")
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 5))
        app.terminate()
        launch(minutes: 9)
        tap("tab.progress")
        tap("muscles.history")
        see("Best · 3 rounds + 2 reps")
    }

    func testIntervalEMOMForegroundExpiryDoesNotLog() {
        startIntervalOneOff("Step", liveClock: true)
        tap("Add block")
        XCTAssertTrue(app.buttons["EMOM"].waitForExistence(timeout: 4))
        tap("EMOM")
        tap("Remove Block 1")
        replace("Block 1 every", from: "1:00", with: "1")
        tap("Done")
        replace("Block 1 rounds", from: "10", with: "2")
        tap("Done")
        tap("Save exercise")
        tap("Decrease rounds done (of 2)")
        tap("Start timer")
        XCTAssertTrue(app.staticTexts["Timer complete"].waitForExistence(timeout: 10))
        see("2 rounds completed")
        tap("Use result")
        see("0 of 1 sets logged")
        XCTAssertEqual(app.textFields["interval.actualRounds"].value as? String, "2")
        tap("Log set")
        seeLog("2 rounds logged")
    }

    func testIntervalLateWakeDiscardAndDelayedAcceptance() {
        startIntervalOneOff("Steps")
        tap("Add block")
        XCTAssertTrue(app.buttons["Work"].waitForExistence(timeout: 4))
        tap("Work")
        tap("Remove Block 1")
        tap("Save exercise")
        tap("Increase seconds")
        tap("interval.countdown")
        XCTAssertTrue(app.buttons["3s"].waitForExistence(timeout: 4))
        tap("3s")
        tap("Start timer")
        see("Get ready")
        app.terminate()
        launch(minutes: 1)
        see("Timer complete")
        see("0:57")
        tap("Discard timer result")
        XCTAssertEqual(app.textFields["interval.actualTime"].value as? String, "50")
        tap("Start timer")
        see("Get ready")
        app.terminate()
        launch(minutes: 3)
        see("Timer complete")
        XCTAssertTrue(app.buttons["Use result"].waitForExistence(timeout: 5))
        app.terminate()
        launch(minutes: 10)
        see("1:55")
        tap("Use result")
        see("0 of 1 sets logged")
        XCTAssertEqual(app.textFields["interval.actualTime"].value as? String, "115")
        tap("Log set")
        seeLog("115 seconds logged")
    }

    func testIntervalTabataPauseSkipEndAndUndo() {
        startIntervalOneOff("Bike")
        replace("Block 1 rounds", from: "8", with: "2")
        tap("Done")
        tap("Save exercise")
        see("Set 1 · tabata 20/10 × 2")
        tap("interval.countdown")
        XCTAssertTrue(app.buttons["3s"].waitForExistence(timeout: 4))
        tap("3s")
        tap("Start timer")
        see("Get ready")
        tap("Skip phase")
        see("Round 1 of 2")
        see("Next · Rest 0:10")
        tap("Pause timer")
        see("Paused")
        app.terminate()
        launch(minutes: 3)
        see("Paused")
        see("Round 1 of 2")
        tap("Resume timer")
        tap("Skip phase")
        see("Rest")
        tap("Skip phase")
        see("Round 2 of 2")
        tap("End timer")
        tap("Keep timer")
        tap("End timer")
        tap("End early")
        see("Ended early")
        tap("Use result")
        see("0 of 1 sets logged")
        replace("interval.actualReps", from: "0", with: "12")
        tap("Done")
        tap("Pause workout")
        tap("Resume workout")
        XCTAssertEqual(app.textFields["interval.actualReps"].value as? String, "12")
        tap("Log set")
        seeLog("12 reps logged")
        tap("Undo last set")
        see("0 of 1 sets logged")
        XCTAssertEqual(app.textFields["interval.actualReps"].value as? String, "0")
        XCTAssertTrue(app.buttons["Start timer"].exists)
    }
}

extension TimerTrainingTests {
    func testStandaloneTimerQuickPauseSaveEditDeleteUndoAndRerun() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.timers")
        XCTAssertTrue(app.buttons["5s"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["5s"].isSelected)
        tap("3s")
        tap("timers.Tabata")
        replace("Block 1 rounds", from: "8", with: "2")
        tap("Done")
        tap("Start timer")
        see("Get ready")
        tap("Skip phase")
        see("Round 1 of 2")
        tap("Pause timer")
        app.terminate()
        launch(minutes: 1, flags: ["-failFirstTimerSave"])
        see("Paused")
        tap("Skip phase")
        tap("Resume timer")
        see("Rest")
        tap("Skip phase")
        see("Round 2 of 2")
        tap("End timer")
        tap("End early")
        tap("Done")
        enter("Timer name", "Bike")
        tap("Done")
        tap("Save timer")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        see("Timer saved")
        tap("Back to timers")
        tap("Edit Bike")
        replace("Timer name", from: "Bike", with: "Spin")
        tap("Done")
        tap("Save changes")
        see("Timer saved")
        tap("Delete timer")
        tap("Cancel")
        tap("Delete timer")
        tap("Delete")
        see("Spin deleted")
        tap("Undo delete")
        see("Timer restored")
        app.terminate()
        launch(minutes: 2)
        tap("workout.timers")
        XCTAssertTrue(app.buttons["3s"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["3s"].isSelected)
        tap("Start Spin")
        see("Get ready")
        app.terminate()
        launch(minutes: 3)
        see("Timer complete")
        see("0:57")
        tap("Done")
        tap("timers.back")
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 5))
    }

    func testTimerDragAndMoveArrowsKeepBlockEdits() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.timers")
        tap("timers.Build a HIIT timer")
        enter("Timer name", "Intervals")
        tap("Done")
        enter("Block 1 name", "Cycle")
        tap("Done")
        let work = app.staticTexts["Block 1 · Work"]
        let rest = app.staticTexts["Block 2 · Rest"]
        let first = app.textFields["Block 1 name"]
        let second = app.textFields["Block 2 name"]
        XCTAssertTrue(work.isHittable)
        XCTAssertTrue(rest.isHittable)
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
        let handle = handles.element(boundBy: 0)
        XCTAssertTrue(handle.waitForExistence(timeout: 3))
        let target = handles.element(boundBy: 1)
        XCTAssertTrue(target.isHittable)
        // Hold at the end: a slow Mac shows the lifted row late, and iOS drops
        // nothing when the finger is gone before that.
        handle.press(forDuration: 0.6, thenDragTo: target, withVelocity: .default, thenHoldForDuration: 1)
        see("Block 1 · Rest")
        see("Block 2 · Work")
        XCTAssertEqual(second.value as? String, "Cycle")
        tap("Move Block 2 up")
        see("Block 1 · Work")
        XCTAssertEqual(first.value as? String, "Cycle")
        tap("Move Block 1 down")
        see("Block 2 · Work")
        tap("Save timer")
        see("Timer saved")
        tap("Back to timers")
        tap("Edit Intervals")
        see("Block 1 · Rest")
        XCTAssertEqual(second.value as? String, "Cycle")
    }

    func testStandaloneTimerBuildHIITAndCancelEdit() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.timers")
        tap("Off")
        tap("timers.Build a HIIT timer")
        enter("Timer name", "Finisher")
        tap("Done")
        enter("Block 1 name", "Burpees")
        tap("Done")
        tap("Add block")
        XCTAssertTrue(app.buttons["AMRAP"].waitForExistence(timeout: 4))
        tap("AMRAP")
        replace("Block 5 time", from: "10:00", with: "2:00")
        tap("Done")
        tap("Save timer")
        see("Timer saved")
        tap("Back to timers")
        tap("Edit Finisher")
        replace("Timer name", from: "Finisher", with: "Unsaved")
        tap("Done")
        tap("Back to timers")
        tap("Start Finisher")
        see("Burpees")
        see("Set 1 of 3")
        tap("+1 round")
        tap("End timer")
        tap("Keep timer")
        tap("End timer")
        tap("End early")
        see("Ended early")
        tap("Done")
        tap("timers.back")
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 5))
    }
}

extension TimerTrainingTests {
    private func timerRepeats(_ increase: Bool) {
        // On iOS 18 the stepper itself never counts as hittable, only its buttons.
        let button = app.steppers.firstMatch.buttons.element(boundBy: increase ? 1 : 0)
        for _ in 0..<4 where !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.isHittable)
        button.tap()
    }

    func testStandaloneTimerHiddenRestAndTrial() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.timers")
        tap("timers.Build a HIIT timer")
        enter("Timer name", "Circuit")
        tap("Done")
        timerRepeats(false)
        replace("Rest between", from: "60", with: "30")
        tap("Done")
        timerRepeats(false)
        tap("Save timer")
        tap("Back to timers")
        tap("Edit Circuit")
        timerRepeats(true)
        replace("Rest between", from: "30", with: "45")
        tap("Done")
        timerRepeats(false)
        for _ in 0..<4 where !app.buttons["Start timer"].isHittable { app.swipeDown() }
        tap("Start timer")
        tap("End timer")
        tap("End early")
        tap("Done")
        timerRepeats(true)
        let rest = app.textFields["Rest between"]
        XCTAssertEqual(rest.value as? String, "45")
        rest.focus(atEnd: true)
        rest.typeText("oops")
        rest.expectText("45oops")
        tap("Done")
        timerRepeats(false)
        tap("Save changes")
        timerRepeats(true)
        XCTAssertEqual(app.textFields["Rest between"].value as? String, "45")
    }

    func testStandaloneTimerNewTrialKeepsRawNameAndRestAcrossRelaunch() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.timers")
        tap("timers.Tabata")
        enter("Timer name", "Bike ")
        tap("Done")
        timerRepeats(true)
        replace("Rest between", from: "0", with: "30")
        tap("Done")
        timerRepeats(false)
        app.swipeDown()
        tap("Start timer")
        see("Bike")
        app.terminate()
        launch(minutes: 5)
        see("Timer complete")
        tap("Done")
        XCTAssertEqual(app.textFields["Timer name"].value as? String, "Bike ")
        timerRepeats(true)
        XCTAssertEqual(app.textFields["Rest between"].value as? String, "30")
        tap("Save timer")
        see("Timer saved")
        XCTAssertEqual(app.textFields["Timer name"].value as? String, "Bike")
    }

    /// On iOS 18, a timer opened right after another one could keep the other's name and times.
    /// Saving it would have overwritten the timer that was tapped.
    func testStandaloneTimerOpensWithItsOwnValues() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.timers")
        let name = app.textFields["Timer name"], rounds = app.textFields["Block 1 rounds"]
        func save(_ text: String) {
            enter("Timer name", text)
            tap("Done")
            tap("Save timer")
            see("Timer saved")
        }
        func open(_ button: String, _ title: String, _ block: String, _ count: String) {
            tap("Back to timers")
            tap(button)
            XCTAssertTrue(rounds.waitForExistence(timeout: 5), button)
            XCTAssertEqual(name.value as? String, title, button)
            XCTAssertEqual(rounds.value as? String, count, button)
            see("Block 1 · \(block)")
        }
        tap("timers.Tabata")
        replace("Block 1 rounds", from: "8", with: "4")
        tap("Done")
        save("Trial")
        // The form of a new timer stays open once it's saved.
        XCTAssertTrue(app.buttons["Save changes"].exists)
        XCTAssertEqual(name.value as? String, "Trial")
        XCTAssertEqual(rounds.value as? String, "4")
        // An empty name reads as its placeholder.
        open("timers.EMOM", "Timer name", "EMOM", "10")
        save("Other")
        open("Edit Trial", "Trial", "Tabata", "4")
        open("Edit Other", "Other", "EMOM", "10")
        open("timers.Tabata", "Timer name", "Tabata", "8")
        enter("Timer name", "Never saved")
        tap("Done")
        open("timers.EMOM", "Timer name", "EMOM", "10")
    }

    func testStandaloneTimerStaleSaveAndStart() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0, flags: ["-staleTimerSave", "-failFirstTimerSave", "-staleTimerTrial"])
        tap("workout.timers")
        tap("timers.Tabata")
        enter("Timer name", "Bike")
        tap("Done")
        replace("Block 1 rounds", from: "8", with: "2")
        tap("Done")
        tap("Save timer")
        XCTAssertTrue(app.alerts["Timers changed"].waitForExistence(timeout: 5))
        tap("OK")
        XCTAssertEqual(app.textFields["Timer name"].value as? String, "Bike")
        XCTAssertEqual(app.textFields["Block 1 rounds"].value as? String, "2")
        tap("Save timer")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        see("Timer saved")
        replace("Timer name", from: "Bike", with: "Trial")
        tap("Done")
        replace("Block 1 rounds", from: "2", with: "4")
        tap("Done")
        tap("Start timer")
        XCTAssertTrue(app.alerts["Timers changed"].waitForExistence(timeout: 5))
        tap("OK")
        XCTAssertEqual(app.textFields["Timer name"].value as? String, "Trial")
        XCTAssertEqual(app.textFields["Block 1 rounds"].value as? String, "4")
        XCTAssertFalse(app.buttons["Delete timer"].exists)
        tap("Save as copy")
        see("Timer saved")
        tap("Back to timers")
        XCTAssertTrue(app.buttons["Edit Changed elsewhere"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "Edit Trial").count, 1)
        XCTAssertFalse(app.buttons["Edit Bike"].exists)
        XCTAssertTrue(app.buttons["10s"].isSelected)
        tap("Edit Changed elsewhere")
        XCTAssertEqual(app.textFields["Block 1 rounds"].value as? String, "2")
        tap("Back to timers")
        tap("Edit Trial")
        XCTAssertEqual(app.textFields["Block 1 rounds"].value as? String, "4")
    }
}

final class GymTrainingTests: TrainingCase {
    private func openGym() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        enter("Exercise name", "Overhead press")
        tap("Done")
        tap("lb")
        tap("Save exercise")
        see("0 of 3 sets logged")
    }

    func testGymFloorSettingsRetryAndRelaunch() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0, flags: ["-failFirstPlates"])
        tap("tab.account")
        tap("account.plates")
        XCTAssertTrue(app.buttons["45 lb bar"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["45 lb bar"].isSelected)
        tap("35 lb bar")
        XCTAssertEqual(app.textFields["plates.bar.lb"].value as? String, "35")
        tap("35 lb plates")
        XCTAssertFalse(app.buttons["35 lb plates"].isSelected)
        tap("kg")
        XCTAssertTrue(app.buttons["20 kg bar"].isSelected)
        XCTAssertTrue(app.buttons["1.25 kg plates"].isSelected)
        replace("plates.bar.kg", from: "20", with: "17.5")
        tap("Done")
        tap("Save plates")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        XCTAssertTrue(app.buttons["account.plates"].waitForExistence(timeout: 5))
        app.terminate()
        launch(minutes: 1)
        tap("tab.account")
        tap("account.plates")
        XCTAssertTrue(app.buttons["35 lb bar"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["35 lb bar"].isSelected)
        XCTAssertTrue(app.buttons["45 lb plates"].isSelected)
        XCTAssertFalse(app.buttons["35 lb plates"].isSelected)
        tap("kg")
        XCTAssertEqual(app.textFields["plates.bar.kg"].value as? String, "17.5")
    }

    func testGymFloorPlateLineNearestPreviewAndSettings() {
        openGym()
        enter("actual.weight", "135")
        tap("Done")
        XCTAssertTrue(app.buttons["Plates: Bar + 45 / side"].exists)
        tap("actual.weight.increase")
        XCTAssertTrue(app.buttons["Plates: Bar + 45 · 2.5 / side"].exists)
        replace("actual.weight", from: "140", with: "45")
        tap("Done")
        XCTAssertTrue(app.buttons["Plates: Just the bar"].exists)
        replace("actual.weight", from: "45", with: "40")
        tap("Done")
        see("Less than the bar (45)")
        replace("actual.weight", from: "40", with: "137.5")
        tap("Done")
        tap("Plates: Can’t load 137.5 · nearest 135 or 140")
        tap("140 lb · Bar + 45 · 2.5 / side")
        XCTAssertEqual(app.textFields["actual.weight"].value as? String, "140")
        tap("Plates: Bar + 45 · 2.5 / side")
        tap("35 lb bar")
        see("Bar + 45 · 5 · 2.5 / side")
        tap("Change plates in settings")
        XCTAssertTrue(app.buttons["45 lb bar"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["45 lb bar"].isSelected)
        tap("35 lb bar")
        tap("Save plates")
        XCTAssertTrue(app.buttons["Plates: Bar + 45 · 5 · 2.5 / side"].waitForExistence(timeout: 5))
        replace("actual.weight", from: "140", with: "135")
        tap("Done")
        XCTAssertTrue(app.buttons["Plates: Bar + 45 · 5 / side"].exists)
        see("0 of 3 sets logged")
        tap("Workout options")
        tap("Add exercise for today")
        enter("Exercise name", "Dumbbell back squat")
        enter("Starting weight", "50")
        tap("Done")
        tap("Save exercise")
        openOrder()
        tap("Go to Dumbbell back squat")
        see("Dumbbell back squat")
        XCTAssertEqual(app.textFields["actual.weight"].value as? String, "50")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Plates:")).count, 0)
        XCTAssertEqual(warmupDisclosures.count, 0)
        see("0 of 6 sets logged")
    }

    func testGymFloorKilogramExerciseOverride() {
        openGym()
        tap("Workout options")
        tap("Edit bar and weight")
        see("Guessed from the name")
        app.pick("kg")
        tap("exercise.bar")
        tap("EZ bar")
        tap("Save load")
        enter("actual.weight", "60")
        tap("Done")
        XCTAssertTrue(app.buttons["Plates: Bar + 25 / side"].exists)
        replace("actual.weight", from: "60", with: "62.5")
        tap("Done")
        XCTAssertTrue(app.buttons["Plates: Bar + 25 · 1.25 / side"].exists)
        tap("workout.log")
        seeLog("62.5 kg × 12 logged")
    }

    private var warmupDisclosures: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Warm-up"))
    }

    func testGymFloorWarmupCountsOnlyVisibleSteps() {
        openGym()
        let bar = app.buttons["Bar × 10 · 45 lb"]
        let last = app.buttons["190 × 1 · 45 · 25 · 2.5 / side"]
        func change(_ old: String, to new: String) {
            tap("Workout options")
            tap("Edit bar and weight")
            if old.isEmpty { enter("load.start", new) }
            else { replace("load.start", from: old, with: new) }
            tap("Done")
            tap("Save load")
        }
        change("", to: "225")
        tap("Warm-up · 4 sets")
        tap(last.label)
        XCTAssertTrue(last.isSelected)
        tap("Warm-up · 4 sets · 1 done")
        change("225", to: "50")
        XCTAssertTrue(app.buttons["Warm-up · 1 set"].waitForExistence(timeout: 5))
        tap("Warm-up · 1 set")
        XCTAssertTrue(bar.exists)
        XCTAssertFalse(bar.isSelected)
        XCTAssertFalse(last.exists)
        tap("Warm-up · 1 set")
        change("50", to: "225")
        tap("Warm-up · 4 sets · 1 done")
        XCTAssertTrue(last.isSelected)
        XCTAssertFalse(bar.isSelected)
        tap(last.label)
        XCTAssertTrue(app.buttons["Warm-up · 4 sets"].exists)
    }

    func testGymFloorIntervalDepartureCancelRetryAndRelaunch() {
        startIntervalOneOff("Steps")
        tap("Add block")
        tap("Work")
        tap("Remove Block 1")
        tap("Save exercise")
        tap("Workout options")
        tap("Add exercise for today")
        app.pick("Reps only")
        enter("Exercise name", "Squat")
        tap("Done")
        tap("Save exercise")
        see("0 of 4 sets logged")
        tap("Start timer")
        see("Get ready")
        XCTAssertFalse(app.buttons["Go to Squat"].exists)
        app.terminate()
        launch(minutes: 1)
        see("Timer complete")
        tap("Use result")
        XCTAssertEqual(app.textFields["interval.actualTime"].value as? String, "55")
        openOrder()
        tap("Go to Squat")
        XCTAssertTrue(app.alerts["Discard interval result?"].waitForExistence(timeout: 4))
        tap("Keep result")
        app.terminate()
        launch(minutes: 2, flags: ["-failFirstFocus"])
        XCTAssertEqual(app.textFields["interval.actualTime"].value as? String, "55")
        openOrder()
        tap("Go to Squat")
        tap("Discard and go")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["interval.actualTime"].value as? String, "55")
        tap("Retry")
        see("Squat")
        XCTAssertFalse(app.textFields["interval.actualTime"].exists)
        openOrder()
        tap("Go to Steps")
        XCTAssertEqual(app.textFields["interval.actualTime"].value as? String, "45")
        see("0 of 4 sets logged")
    }

    func testGymFloorWarmupNavigationResumeAndWorkOnly() {
        openGym()
        XCTAssertEqual(warmupDisclosures.count, 0)
        tap("Workout options")
        tap("Edit bar and weight")
        enter("load.start", "225")
        tap("Done")
        tap("Save load")
        XCTAssertTrue(app.buttons["Warm-up · 4 sets"].waitForExistence(timeout: 5))
        XCTAssertEqual(warmupDisclosures.count, 1)
        XCTAssertFalse(app.buttons["Bar × 10 · 45 lb"].exists)
        XCTAssertFalse(app.buttons["110 × 5 · 25 · 5 · 2.5 / side"].exists)
        XCTAssertFalse(app.buttons["155 × 3 · 45 · 10 / side"].exists)
        XCTAssertFalse(app.buttons["190 × 1 · 45 · 25 · 2.5 / side"].exists)
        tap("Warm-up · 4 sets")
        tap("Bar × 10 · 45 lb")
        tap("110 × 5 · 25 · 5 · 2.5 / side")
        XCTAssertTrue(app.buttons["110 × 5 · 25 · 5 · 2.5 / side"].isSelected)
        XCTAssertTrue(app.buttons["155 × 3 · 45 · 10 / side"].exists)
        XCTAssertTrue(app.buttons["190 × 1 · 45 · 25 · 2.5 / side"].exists)
        tap("Warm-up · 4 sets · 2 done")
        tap("Workout options")
        tap("Add exercise for today")
        app.pick("Reps only")
        enter("Exercise name", "Squat")
        tap("Done")
        tap("Save exercise")
        see("0 of 6 sets logged")
        openOrder()
        tap("Go to Squat")
        see("Squat")
        XCTAssertFalse(app.textFields["actual.weight"].exists)
        XCTAssertEqual(warmupDisclosures.count, 0)
        openOrder()
        tap("Go to Overhead press")
        see("Overhead press")
        app.terminate()
        launch(minutes: 1)
        XCTAssertTrue(app.buttons["Warm-up · 4 sets · 2 done"].waitForExistence(timeout: 5))
        see("0 of 6 sets logged")
        tap("workout.log")
        see("1 of 6 sets logged")
        XCTAssertEqual(warmupDisclosures.count, 0)
        seeLog("225 lb × 12 logged")
    }
}

extension GymTrainingTests {
    func testSetTypesWarmupAMRAPDropRetryAndRelaunch() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0, flags: ["-failFirstLog"])
        tap("workout.newProgram")
        enter("Program name", "Volume")
        tap("Next: edit program")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Pull")
        tap("Save day")
        tap("Add exercise to Pull")
        enter("Exercise name", "Row")
        enter("Starting weight", "100")
        tap("Done")
        // On an iPhone 16 this row is under the home indicator, where a tap doesn't open its menu.
        let lastSet = app.buttons["exercise.lastSet"]
        if lastSet.settlesOnScreen(), lastSet.frame.maxY > app.frame.maxY - 34 { app.swipeUp(velocity: .slow) }
        tap("exercise.lastSet")
        tap("AMRAP")
        tap("Save exercise")
        see("Set 3 · 100 lb × 12+ · AMRAP")
        tap("Start Pull")
        tap("workout.setType")
        tap("Warm-up")
        enter("actual.weight", "50")
        tap("Done")
        tap("workout.log")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        tap("Retry")
        see("Work sets · 0")
        tap("workout.log")
        see("Set 3 · 100 lb × 12+")
        tap("workout.setType")
        tap("Normal")
        see("Set 3 · 100 lb × 12")
        tap("workout.log")
        seeLog("Row · Set 3")
        tap("Undo last set")
        see("2 of 3 sets logged")
        see("Set 3 · 100 lb × 12+")
        enter("actual.reps", "15")
        tap("Done")
        tap("workout.log")
        seeLog("Row · Set 3 · AMRAP")
        tap("Add drop set · Row")
        see("Set 4 · Drop ≈ 80 lb")
        app.terminate()
        launch(minutes: 1)
        see("Set 4 · Drop ≈ 80 lb")
        tap("workout.log")
        see("Work sets · 3")
        seeLog("Row · Set 4 · Drop set")
        seeLog("80 lb × 12 logged")
        tap("Change type for Row, set 4, Drop set")
        tap("Normal")
        app.swipeDown()
        tap("Undo type change")
        seeLog("Row · Set 4 · Drop set")
        tap("Finish workout")
        see("Week 2 of 6")
        app.expandWorkoutDay()
        see("Set 3 · 105 lb × 12+ · AMRAP")
        tap("tab.progress")
        tap("muscles.history")
        see("Top · 100 lb × 15")
    }

    func testSetTypesRepsAndTimeChoicesPreserveTypedValues() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        app.pick("Reps only")
        enter("Exercise name", "Pull-up")
        tap("Done")
        tap("Save exercise")
        enter("actual.reps", "13")
        tap("Done")
        tap("workout.setType")
        XCTAssertFalse(app.buttons["Drop set"].exists)
        tap("AMRAP")
        tap("workout.log")
        seeLog("13 reps logged")
        tap("Workout options")
        tap("Add exercise for today")
        app.pick("Time")
        enter("Exercise name", "Hold")
        tap("Done")
        tap("Save exercise")
        openOrder()
        tap("Go to Hold")
        app.swipeDown()
        tap("Add five seconds")
        XCTAssertEqual(app.textFields["actual.seconds"].value as? String, "50")
        tap("workout.setType")
        XCTAssertFalse(app.buttons["Drop set"].exists)
        XCTAssertFalse(app.buttons["AMRAP"].exists)
        tap("To failure")
        XCTAssertEqual(app.textFields["actual.seconds"].value as? String, "50")
        tap("workout.log")
        see("2 of 6 sets logged")
        app.terminate()
        launch(minutes: 1)
        see("2 of 6 sets logged")
        // Hold follows all three Pull-up rows in the lazy workout list.
        openOrder()
        let saved = app.staticTexts["Hold · Set 1 · To failure"]
        for _ in 0..<3 where !saved.isHittable { app.swipeUp() }
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        see("50 seconds logged")
    }
}

extension TrainingTests {
    func testStrengthAOpensOnlyRequestedDetailsAndKeepsLoggingPosition() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        launch(minutes: 0)
        tap("workout.newProgram")
        tap("From a template")
        tap("strength + cardio, 5 days")
        tap("templates.blank")
        tap("Create program")
        let start = app.buttons["Start strength a"]
        for _ in 0..<7 where !start.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(start.isHittable)
        start.tap()
        see("0 of 19 sets logged")
        let header = app.staticTexts["home.title"]
        XCTAssertEqual(header.label, "strength a")
        see("dumbbell back squat")
        let range = app.staticTexts["workout.range"]
        XCTAssertTrue(range.label.contains("8-12"))
        let log = app.buttons["workout.log"]
        let position = log.frame.midY
        let clock = app.staticTexts["Active 0:00"]
        let clockX = clock.frame.maxX
        XCTAssertTrue(log.isHittable)
        log.tap()
        see("1 of 19 sets logged")
        see("Rest 1:30")
        XCTAssertEqual(clock.frame.maxX, clockX, accuracy: 1)
        XCTAssertEqual(log.frame.midY, position, accuracy: 1)
        app.terminate()
        launch(minutes: 2)
        see("Rest complete")
        XCTAssertEqual(app.staticTexts["Active 2:00"].frame.maxX, clockX, accuracy: 1)
        XCTAssertEqual(log.frame.midY, position, accuracy: 1)
        enter("actual.weight", "45")
        tap("Done")
        let goals = app.buttons["workout.goals"]
        let order = app.buttons["workout.order"]
        for _ in 0..<4 where !goals.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertEqual(goals.value as? String, "Collapsed")
        XCTAssertEqual(order.value as? String, "Collapsed")
        XCTAssertFalse(app.staticTexts["Week 2 goals"].exists)
        goals.tap()
        XCTAssertEqual(goals.value as? String, "Expanded")
        if !app.staticTexts["Week 2 goals"].firstMatch.exists { app.swipeUp(velocity: .slow) }
        see("Week 2 goals")
        if !goals.isHittable { app.swipeDown(velocity: .slow) }
        goals.tap()
        XCTAssertEqual(goals.value as? String, "Collapsed")
        openOrder()
        see("dumbbell back squat · Set 1")
        order.tap()
        for _ in 0..<3 where !header.isHittable { app.swipeDown() }
        XCTAssertEqual(app.textFields["actual.weight"].value as? String, "45")
        tap("Pause workout")
        see("Paused at 2:00")
        tap("Resume workout")
        XCTAssertEqual(app.textFields["actual.weight"].value as? String, "45")
    }
}
