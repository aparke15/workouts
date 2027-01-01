import XCTest

// Workout corrections with Undo (#121 item 3, ios/docs/workout-corrections.md).
// Synthetic offline data in a UUID-scoped database only.
@MainActor
final class WorkoutCorrectionTests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(at instant: Int64 = 1_793_418_000_000, _ flags: [String] = []) {
        continueAfterFailure = false
        if app.launchEnvironment["WORKOUT_TEST_ID"] == nil { app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString }
        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
        app.launchEnvironment["WORKOUT_TEST_NOW"] = String(instant)
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    private func reveal(_ control: XCUIElement, line: UInt = #line) {
        func reachable() -> Bool { control.exists && control.isHittable && !control.isUnderHomeBar }
        if reachable() { return }
        _ = control.wait(for: \.isHittable, toEqual: true, timeout: 2)
        for _ in 0..<6 where !reachable() { app.swipeUp(velocity: .slow) }
        for _ in 0..<6 where !reachable() { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(control.isHittable, control.description, line: line)
    }

    private func tap(_ id: String, line: UInt = #line) {
        tap(app.buttons[id].firstMatch, id, line: line)
    }

    private func tap(_ control: XCUIElement, _ name: String, line: UInt = #line) {
        reveal(control, line: line)
        XCTAssertTrue(control.isEnabled || control.wait(for: \.isEnabled, toEqual: true, timeout: 4), name, line: line)
        app.letAlertOpen()
        control.tap()
    }

    private func starting(_ prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    private func enter(_ id: String, _ text: String, line: UInt = #line) {
        let field = app.textFields[id].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), id, line: line)
        reveal(field, line: line)
        field.tap()
        field.typeText(text)
    }

    private func see(_ label: String, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[label].firstMatch.waitForExistence(timeout: 6), label, line: line)
    }

    /// The Undo bar lasts five seconds. Tap it while it is offered.
    private func undo(_ notice: String, line: UInt = #line) {
        let text = app.staticTexts["correction.notice"]
        XCTAssertTrue(text.exists || text.waitForExistence(timeout: 5), line: line)
        XCTAssertEqual(text.label, notice, line: line)
        let button = app.buttons["correction.undo"]
        XCTAssertTrue(button.isHittable, line: line)
        XCTAssertGreaterThanOrEqual(button.frame.height, 44 - 0.001, line: line)
        button.tap()
        XCTAssertTrue(app.staticTexts["Change undone."].waitForExistence(timeout: 5), line: line)
    }

    /// Forms are filled in at the default size first. At large text a label and its field are one tall element.
    private func relaunchLarge(_ flags: [String] = []) {
        app.terminate()
        launch(flags + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
    }

    /// The notice once pushed the tabs up, and they dropped back under a finger meant for Undo.
    func testUndoNoticeLeavesTheTabsInPlaceAndCatchesALateTap() {
        launch()
        createPull(start: false)
        see("Week 1 of 6")
        relaunchLarge(["-holdEndedNotice"])
        let tab = app.buttons["tab.workout"]
        XCTAssertTrue(tab.waitForExistence(timeout: 6))
        let before = tab.frame
        tap("Start Pull")
        tap("Workout options")
        tap("Finish early")
        app.alerts.buttons["Finish and skip"].tap()
        let undo = app.buttons["correction.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 6))
        let offer = undo.frame, notice = app.staticTexts["correction.notice"].frame
        XCTAssertEqual(tab.frame, before)
        XCTAssertLessThanOrEqual(max(offer.maxY, notice.maxY), before.minY)
        XCTAssertGreaterThanOrEqual(offer.height, 44 - 0.001)
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: false, timeout: 12))
        XCTAssertEqual(tab.frame, before)

        // Something that opens a sheet is now where Undo was. The fading notice still covers it.
        let target = app.buttons["workout.oneOff"]
        for _ in 0..<6 where !target.exists || !target.frame.intersects(offer) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        }
        let both = target.frame.intersection(offer)
        XCTAssertFalse(both.isEmpty, "New Workout \(target.frame), Undo was \(offer)")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: both.midX, dy: both.midY)).tap()
        XCTAssertFalse(app.buttons["Start blank workout"].waitForExistence(timeout: 2))
        XCTAssertTrue(tab.isSelected)
    }

    func testUndoNoticeSitsAboveThePinnedLogButton() {
        launch()
        createPull(start: false)
        see("Week 1 of 6")
        relaunchLarge()
        tap("Start Pull")
        see("0 of 3 sets logged")
        let undo = app.buttons["correction.undo"], log = app.buttons["workout.log"]
        XCTAssertTrue(log.isHittable)
        let before = log.frame
        tap("Workout options")
        tap("Add set · Row")
        XCTAssertTrue(undo.waitForExistence(timeout: 6))
        XCTAssertEqual(log.frame, before)
        XCTAssertTrue(log.isHittable)
        XCTAssertLessThanOrEqual(undo.frame.maxY, before.minY)
        XCTAssertLessThanOrEqual(app.staticTexts["correction.notice"].frame.maxY, before.minY)
        XCTAssertTrue(undo.waitForNonExistence(timeout: 12))
        XCTAssertEqual(log.frame, before)
    }

    private func createPull(start: Bool, exerciseName: String = "Row") {
        tap("workout.newProgram")
        enter("Program name", "Timing")
        tap("Next: edit program")
        tap("Create program")
        tap("Add day")
        enter("Day name", "Pull")
        tap("Save day")
        tap("Add exercise to Pull")
        enter("Exercise name", exerciseName)
        enter("Starting weight", "20")
        tap("Done")
        tap("Save exercise")
        if start { tap("Start Pull") }
    }

    private func openOrder() {
        let order = app.buttons["workout.order"]
        reveal(order)
        if order.value as? String == "Collapsed" { order.tap() }
        XCTAssertEqual(order.value as? String, "Expanded")
    }

    func testOneTapSwapCarriesLastWeightThenUndoes() {
        launch()
        createPull(start: true, exerciseName: "Lat pulldown")
        tap("workout.swap")
        tap("pull-up negatives")
        enter("swap.weight", "30")
        tap("Done")
        tap("Save swap")
        see("Set 1 · 30 lb × 12")
        tap("workout.log")
        see("1 of 3 sets logged")
        tap("Workout options")
        tap("Finish early")
        tap("Finish and skip")
        see("Week 2 of 6")
        tap("Start Pull")
        tap("workout.swap")
        let now = app.buttons["swap.now.pull-up negatives"]
        XCTAssertTrue(now.waitForExistence(timeout: 6))
        reveal(now)
        XCTAssertEqual(now.value as? String, "Last weight · 30 lb")
        XCTAssertGreaterThanOrEqual(now.frame.height, 44 - 0.001, "Swap now touch area")
        now.tap()
        see("Set 1 · 30 lb × 12")
        undo("Lat pulldown swapped for today.")
        see("Lat pulldown")
        see("0 of 3 sets logged")
    }

    /// The keyboard's bar once covered part of the field and took its taps.
    func testSwapWeightFieldTakesTapsWithTheKeyboardUp() {
        launch()
        createPull(start: true)
        tap("workout.swap")
        enter("Replacement name", "Pulldown")
        XCTAssertTrue(app.staticTexts["Suggestions"].waitForExistence(timeout: 4))
        let weight = app.textFields["swap.weight"], bar = app.buttons["Done"].firstMatch
        XCTAssertTrue(bar.isHittable)
        XCTAssertLessThanOrEqual(weight.frame.maxY, bar.frame.minY)
        // The lowest visible part, which the bar used to cover.
        weight.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        weight.typeText("15")
        weight.expectText("15")
    }

    /// Something else changed the program, so nothing is undone and the person is told.
    func testRefusedUndoSaysSoAndKeepsTheSwap() {
        launch(["-staleUndo"])
        createPull(start: true)
        tap("workout.swap")
        enter("Replacement name", "Pulldown")
        tap("Done")
        enter("swap.weight", "15")
        tap("Done")
        tap("Save swap")
        see("Set 1 · 15 lb × 12")
        XCTAssertTrue(app.buttons["correction.undo"].waitForExistence(timeout: 5))
        app.buttons["correction.undo"].tap()
        let alert = app.alerts["Couldn’t save change"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        XCTAssertTrue(alert.staticTexts.element(matching: NSPredicate(format: "label BEGINSWITH %@", "Couldn’t undo.")).exists)
        alert.buttons["OK"].tap()
        see("Set 1 · 15 lb × 12")
        XCTAssertFalse(app.buttons["correction.undo"].exists)
    }

    func testUndoTodaySwapThenDiscardPreservesTheSameWorkout() {
        launch()
        createPull(start: true)
        tap("workout.log")
        see("1 of 3 sets logged")
        tap("workout.swap")
        enter("Replacement name", "Pulldown")
        enter("swap.weight", "15")
        tap("Done")
        tap("Save swap")
        see("Set 1 · 15 lb × 12")
        undo("Row swapped for today.")
        see("Set 2 · 20 lb × 12")
        tap("Workout options")
        tap("Discard workout")
        let alert = app.alerts["Discard this workout?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Discard"].tap()
        see("Workout discarded.")
        undo("Workout discarded.")
        see("1 of 3 sets logged")
        see("Set 2 · 20 lb × 12")
        app.terminate()
        launch()
        see("1 of 3 sets logged")
        see("Set 2 · 20 lb × 12")
        XCTAssertFalse(app.buttons["correction.undo"].exists)
    }

    func testCorrectWorkoutSetAddSetAndUndoEarlyFinish() {
        launch()
        createPull(start: true)
        tap("workout.log")
        see("1 of 3 sets logged")
        openOrder()
        let correct = starting("workout.correct.")
        reveal(correct)
        XCTAssertGreaterThanOrEqual(correct.frame.height, 44 - 0.001) // Before the tap: on iOS 18 a sheet shrinks the page behind it.
        tap(correct, "Correct set")
        see("Correct set")
        XCTAssertEqual(app.textFields["correction.weight"].value as? String, "20")
        enter("correction.weight", "22.5")
        tap("Done")
        tap("correction.save")
        see("Row set corrected.")
        openOrder()
        see("22.5 lb × 12 logged")
        undo("Row set corrected.")
        openOrder()
        see("20 lb × 12 logged")
        // The one-step set undo is retired by a correction.
        XCTAssertFalse(app.buttons["Undo last set"].exists)

        // The expanded workout order is below the workout menu.
        app.swipeDown()
        tap("Workout options")
        tap("Add set · Row")
        see("Set added to Row.")
        see("1 of 4 sets logged")

        tap("Workout options")
        tap("Finish early")
        XCTAssertTrue(app.alerts["Finish early?"].waitForExistence(timeout: 4))
        tap("Finish and skip")
        see("Week 2 of 6")
        undo("Pull finished early.")
        see("1 of 4 sets logged")
        app.terminate()

        // A relaunch keeps the reopened workout and offers no stale Undo.
        launch()
        see("1 of 4 sets logged")
        XCTAssertFalse(app.buttons["correction.undo"].exists)
    }

    func testCorrectIntervalInWorkoutThenFromProgressAfterRelaunch() {
        launch()
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        tap("Timer")
        enter("Exercise name", "Morning circuit")
        tap("Done")
        tap("Add block")
        tap("AMRAP")
        tap("Remove Block 1")
        tap("Save exercise")
        tap("Increase rounds")
        tap("Increase extra reps")
        tap("Log set")
        see("1 of 1 sets logged")
        openOrder()
        tap(starting("workout.correct."), "Correct interval")
        let rounds = app.textFields["correction.rounds"]
        let extra = app.textFields["correction.reps"]
        XCTAssertTrue(rounds.waitForExistence(timeout: 5))
        XCTAssertEqual(rounds.value as? String, "1")
        XCTAssertEqual(extra.value as? String, "1")
        XCTAssertFalse(app.buttons["correction.type"].exists)
        enter("correction.rounds", "4")
        tap("Done")
        enter("correction.reps", "2")
        tap("Done")
        tap("correction.save")
        see("Morning circuit set corrected.")
        openOrder()
        see("4 rounds + 2 reps logged")
        tap("Finish workout")
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 5))
        app.terminate()
        launch(at: 1_793_418_060_000)
        tap("tab.progress")
        tap("muscles.history")
        tap("history.exercise.Morning circuit")
        let selected = app.staticTexts["history.value"]
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertEqual(selected.label, "4 rounds + 2 reps")
        tap(starting("history.correct."), "Correct completed interval")
        XCTAssertTrue(extra.waitForExistence(timeout: 5))
        XCTAssertEqual(extra.value as? String, "2")
        enter("correction.reps", "7")
        tap("correction.keyboard.done")
        tap("correction.save")
        XCTAssertTrue(app.buttons["history.done"].waitForNonExistence(timeout: 5))
        tap("history.exercise.Morning circuit")
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertEqual(selected.label, "4 rounds + 7 reps")
    }

    func testCorrectionRetryKeepsTheSheetAndCommitsOnce() {
        launch(at: 1_793_418_000_000, ["-failFirstCorrectionEdit"])
        createPull(start: true)
        tap("workout.log")
        openOrder()
        tap(starting("workout.correct."), "Correct set")
        enter("correction.reps", "9")
        tap("Done")
        tap("correction.save")
        XCTAssertTrue(app.alerts["Couldn’t save"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["correction.reps"].exists)
        tap("Retry")
        see("Row set corrected.")
        openOrder()
        see("20 lb × 9 logged")
    }

    func testCorrectionFromProgressKeepsSearchAndInvalidatesObsoleteRetry() {
        launch(at: 1_793_418_000_000, ["-failFirstCorrectionEdit"])
        createPull(start: true)
        tap("workout.log")
        tap("Workout options")
        tap("Finish early")
        tap("Finish and skip")
        see("Week 2 of 6")
        tap("tab.progress")
        tap("muscles.history")
        enter("history.search", "Row")
        app.keyboards.buttons["Search"].tap()
        tap("history.exercise.Row")
        tap("history.measure.top")
        XCTAssertEqual(app.staticTexts["history.value"].label, "20 lb × 12")
        tap(starting("history.correct."), "Correct set")
        see("Timing · Week 1 · Pull")
        enter("correction.weight", "30")
        tap("correction.keyboard.done")
        tap("correction.save")
        let retry = app.buttons["correction.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        enter("correction.weight", "25")
        tap("correction.keyboard.done")
        XCTAssertFalse(retry.exists)
        tap("correction.save")
        XCTAssertTrue(app.buttons["history.done"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["correction.undo"].wait(for: \.isHittable, toEqual: true, timeout: 4))
        undo("Row set corrected.")
        XCTAssertEqual(app.textFields["history.search"].value as? String, "Row")
        tap("history.exercise.Row")
        tap("history.measure.top")
        XCTAssertEqual(app.staticTexts["history.value"].label, "20 lb × 12")
        tap(starting("history.correct."), "Correct set")
        enter("correction.weight", "25")
        tap("correction.keyboard.done")
        tap("correction.save")
        see("Row set corrected.")
        tap("history.exercise.Row")
        tap("history.measure.top")
        XCTAssertEqual(app.staticTexts["history.value"].label, "25 lb × 12")
    }

    func testCorrectionHistoryFillsOnlyOnSelectionInManualGoal() {
        launch()
        createPull(start: true)
        enter("actual.weight", "27.5")
        tap("Done")
        tap("workout.log")
        tap("workout.log")
        tap("workout.log")
        tap("Finish workout")
        see("Week 2 of 6")
        tap(starting("workout.preview."), "Pull")
        tap("Set manual goal")
        let weight = app.textFields["goal.weight"]
        XCTAssertTrue(weight.waitForExistence(timeout: 5))
        let proposed = weight.value as? String
        tap("editor.history")
        tap("history.measure.top")
        XCTAssertEqual(app.staticTexts["history.value"].label, "27.5 lb × 12")
        tap("history.done")
        XCTAssertTrue(weight.waitForExistence(timeout: 5))
        XCTAssertEqual(weight.value as? String, proposed)
        tap("goal.fill.last")
        XCTAssertEqual(weight.value as? String, "27.5")
        XCTAssertEqual(app.textFields["goal.reps"].value as? String, "12")
        tap("Save goal")
        see("Set 1 · 27.5 lb × 12 · Manual")
    }

    func testWeekSetsSidesAndPermanentReplacement() {
        launch()
        createPull(start: false)
        app.expandWorkoutDay("Pull")
        tap(starting("exercise.settings."), "Sets, sides and replacement")
        see("Week 1 · 3 sets")
        tap("exercise.sets.add")
        tap("Week 1 and later weeks")
        let message = app.staticTexts["Row sets changed."]
        XCTAssertTrue(message.exists || message.waitForExistence(timeout: 4))
        // Undo is only offered for five seconds, so look for the fourth set on
        // the day card. Reopening the settings can take longer on a slow Mac.
        let fourth = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Set 4 ·'")).firstMatch
        XCTAssertTrue(fourth.exists || fourth.waitForExistence(timeout: 4))
        undo("Row sets changed.")
        tap(starting("exercise.settings."), "Sets, sides and replacement")
        see("Week 1 · 3 sets")

        // Explicit sides replace the guess from the name.
        see("Guessed from the name. Saving keeps your choice.")
        let side = app.switches["exercise.side.weight"]
        reveal(side)
        XCTAssertEqual(side.value as? String, "0")
        side.switches.firstMatch.tap()
        tap("exercise.side.save")
        see("Row sides changed.")

        tap(starting("exercise.settings."), "Sets, sides and replacement")
        XCTAssertEqual(app.switches["exercise.side.weight"].value as? String, "1")
        XCTAssertFalse(app.staticTexts["Guessed from the name. Saving keeps your choice."].exists)
        tap("exercise.replace")
        see("Nothing is logged yet. Row is renamed for every week.")
        enter("replace.name", "Seated row")
        tap("Done")
        tap("replace.save")
        see("Row replaced.")
        see("Seated row")
    }

    func testCorrectCompletedSetFromWeekAndUndoDeletion() {
        let end: Int64 = 1_793_420_100_000
        launch()
        createPull(start: true)
        tap("workout.log")
        see("1 of 3 sets logged")
        // Keep the set on October 30 and finish on October 31. Deleting
        // the workout should leave its set on the original training date.
        app.terminate()
        launch(at: end)
        see("1 of 3 sets logged")
        tap("Workout options")
        tap("Finish early")
        tap("Finish and skip")
        see("Week 2 of 6")
        app.terminate()

        launch(at: end)
        tap("week.strength.earlier")
        tap(starting("workout.preview."), "Pull")
        let correct = starting("week.correct.")
        // Before the tap. On iOS 18 the next sheet shrinks this one.
        reveal(correct)
        XCTAssertGreaterThanOrEqual(correct.frame.height, 44 - 0.001)
        tap(correct, "Correct")
        see("Timing · Week 1 · Pull")
        enter("correction.weight", "17.5")
        tap("Done")
        tap("correction.save")
        see("Row set corrected.")
        see("Set 1 · 17.5 lb × 12 logged")

        tap("tab.calendar")
        tap("Edit Pull")
        tap("Delete workout")
        XCTAssertTrue(app.staticTexts["Your logged sets will stay. You can undo right after deleting."].waitForExistence(timeout: 4))
        tap("Delete")
        see("No workouts")
        undo("Pull deleted.")
        XCTAssertTrue(app.buttons["Edit Pull"].waitForExistence(timeout: 5))
    }
}
