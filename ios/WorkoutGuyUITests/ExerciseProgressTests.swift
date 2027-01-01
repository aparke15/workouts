import XCTest

@MainActor
final class ExerciseProgressUITests: XCTestCase {
    private let fixture = ControlsFixture()
    private var app: XCUIApplication { fixture.app }

    private func history() {
        fixture.tap("tab.progress")
        fixture.tap("muscles.history")
        XCTAssertTrue(app.textFields["history.search"].wait(for: \.isHittable, toEqual: true, timeout: 6))
    }

    private func complete() {
        for _ in 1...3 { fixture.tap("workout.log") }
        fixture.tap("Finish workout")
        XCTAssertTrue(app.buttons["tab.progress"].waitForExistence(timeout: 6))
    }

    func testExerciseProgressSearchRecordsAndFilters() {
        continueAfterFailure = false
        // "squat" adds rows under the name. The starting weight has to stay clear of the keyboard's bar.
        fixture.open(.empty, exercise: "squat")
        complete()
        history()
        fixture.enter("history.search", "bench")
        XCTAssertTrue(app.staticTexts["history.noMatches"].waitForExistence(timeout: 4))
        fixture.tap("history.clear")
        fixture.enter("history.search", "back  squat")
        app.keyboards.buttons["Search"].tap()
        fixture.tap("history.exercise.squat")
        let value = app.staticTexts["history.value"]
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertEqual(value.label, "28 lb")
        XCTAssertFalse(app.buttons["history.earlier"].isEnabled)
        XCTAssertFalse(app.buttons["history.later"].isEnabled)
        for (id, expected) in [("top", "20 lb × 12"), ("volume", "720 lb"), ("reps", "12 reps"), ("estimatedMax", "28 lb")] {
            fixture.tap("history.measure." + id)
            XCTAssertTrue(app.buttons["history.measure." + id].isSelected)
            XCTAssertEqual(value.label, expected)
        }
        let top = app.descendants(matching: .any)["history.record.top"]
        for _ in 0..<4 where !top.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(top.isHittable)
        XCTAssertTrue(top.label.contains("20 lb × 12"), top.label)
        fixture.tap("history.done")
        XCTAssertTrue(app.buttons["history.exercise.squat"].waitForExistence(timeout: 5))
        fixture.tap("history.metric")
        fixture.tap("Timed")
        XCTAssertTrue(app.staticTexts["history.noMatches"].waitForExistence(timeout: 5))
        fixture.tap("history.reset")
        XCTAssertTrue(app.buttons["history.exercise.squat"].waitForExistence(timeout: 5))
    }

    private func startLaterPress() {
        continueAfterFailure = false
        fixture.open(.empty, exercise: "Press")
        complete()
        app.terminate()
        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1803456000000" // 40 local days later
        app.launch()
        fixture.tap("workout.oneOff")
        fixture.tap("Start blank workout")
        fixture.tap("Add exercise for today")
        fixture.enter("Exercise name", "Press")
        fixture.enter("Starting weight", "30")
        fixture.tap("Done")
        fixture.tap("Save exercise")
    }

    func testExerciseProgressEarlierSessionRecordNoticeAndPeriod() {
        startLaterPress()
        fixture.tap("workout.log")
        let notice = app.staticTexts["workout.record"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(notice.label.contains("Heaviest"), notice.label)
        fixture.tap("workout.log")
        fixture.tap("workout.log")
        fixture.tap("Finish workout")
        history()
        fixture.tap("history.exercise.Press")
        fixture.tap("history.measure.top")
        let value = app.staticTexts["history.value"]
        XCTAssertEqual(value.label, "30 lb × 12")
        fixture.tap("history.earlier")
        XCTAssertEqual(value.label, "20 lb × 12")
        XCTAssertFalse(app.buttons["history.earlier"].isEnabled)
        fixture.tap("history.later")
        XCTAssertEqual(value.label, "30 lb × 12")
        // A finger on the chart does the same, also if it drifts a little.
        let chart = app.descendants(matching: .any)["history.chart"].firstMatch
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: chart.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.65)))
        XCTAssertTrue(value.wait(for: \.label, toEqual: "20 lb × 12", timeout: 4), value.label)
        fixture.tap("history.done")
        fixture.tap("history.range")
        fixture.tap("4 weeks")
        fixture.tap("history.exercise.Press")
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["history.earlier"].isEnabled)
    }

    func testSwitchingExerciseDoesNotRepeatAnExpiredRecord() {
        startLaterPress()
        fixture.tap("Workout options")
        fixture.tap("Add exercise for today")
        fixture.enter("Exercise name", "Row")
        fixture.enter("Starting weight", "10")
        fixture.tap("Done")
        fixture.tap("Save exercise")
        fixture.tap("workout.log")
        let notice = app.staticTexts["workout.record"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(notice.waitForNonExistence(timeout: 6))
        let order = app.buttons["workout.order"]
        for _ in 0..<5 where !order.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(order.isHittable)
        if order.value as? String == "Collapsed" { order.tap() }
        let row = app.buttons["Go to Row"]
        for _ in 0..<6 where !row.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.isHittable)
        row.tap()
        XCTAssertTrue(app.staticTexts["Set 1 · 10 lb × 12"].waitForExistence(timeout: 5))
        XCTAssertFalse(notice.waitForExistence(timeout: 2))
    }

    func testExerciseProgressInWorkoutKeepsDraftAndDoesNotLog() {
        continueAfterFailure = false
        fixture.open(.empty)
        fixture.tap("workout.log")
        fixture.enter("actual.weight", "31.5")
        fixture.tap("Done")
        fixture.tap("Workout options")
        fixture.tap("workout.history")
        let value = app.staticTexts["history.value"]
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertEqual(value.label, "28 lb")
        fixture.tap("history.done")
        XCTAssertTrue(app.textFields["actual.weight"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["actual.weight"].value as? String, "31.5")
        XCTAssertTrue(app.staticTexts["1 of 3 sets logged"].exists)
    }

    func testExerciseProgressFromProgramEditorRetainsUnsavedName() {
        continueAfterFailure = false
        fixture.open(.empty, exercise: "Press")
        complete()
        fixture.tap("workout.newProgram")
        fixture.tap("From a template")
        fixture.tap("strength + cardio, 5 days")
        fixture.tap("templates.blank")
        fixture.tap("Create program")
        fixture.tap("program.edit.strength")
        fixture.enter("edit.name", "Winter")
        app.textFields["edit.name"].expectText("Winter")
        fixture.tap("Done")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        let historyButton = app.buttons["editor.history"]
        for _ in 0..<7 where !historyButton.isHittable { app.swipeUp() }
        XCTAssertTrue(historyButton.isHittable)
        historyButton.tap()
        XCTAssertTrue(app.staticTexts["history.activity"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["history.activity"].label.contains("1 day in the last 4 weeks"))
        fixture.tap("history.exercise.Press")
        let value = app.staticTexts["history.value"]
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertEqual(value.label, "28 lb")
        fixture.tap("history.done")
        fixture.tap("history.closeList")
        fixture.tap("edit.save")
        XCTAssertTrue(app.staticTexts["Winter"].waitForExistence(timeout: 5))
    }
}
