import XCTest

@MainActor
final class BuiltinTemplateTests: XCTestCase {
    private let app = XCUIApplication()
    private let scope = UUID().uuidString

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = scope
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        app.launch()
        let header = app.staticTexts["home.title"]
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertEqual(header.value as? String, "Network guard active")
    }

    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 6), id, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 4), id, line: line)
        button.tap()
    }

    private func see(_ label: String, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[label].firstMatch.waitForExistence(timeout: 6), label, line: line)
    }

    private func browse() {
        tap("From a template")
        tap("templates.programs")
    }

    func testFilterInspectBackAndCreateWithWeight() {
        launch()
        tap("workout.newProgram")
        browse()
        tap("templates.days")
        tap("4 days")
        XCTAssertTrue(app.buttons["templates.pick.upper-lower-4"].waitForExistence(timeout: 4))
        tap("templates.gear")
        tap("Dumbbells")
        see("No templates match")
        tap("templates.clear")
        tap("templates.gear")
        tap("Dumbbells")
        tap("templates.inspect.dumbbell-full-body-3")
        let detail = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "goblet squat", "3 × 8-12 · double progression, +5 lb · rest 1:30"))
        XCTAssertTrue(detail.firstMatch.waitForExistence(timeout: 5))
        tap("templates.use")
        let name = app.textFields["templates.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 4))
        let original = "dumbbells at home, 3 days"
        XCTAssertEqual(name.value as? String, original)
        tap("templates.days")
        tap("4 days")
        XCTAssertFalse(app.buttons["templates.next"].isEnabled)
        tap("templates.clear")
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.5)).tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count) + "Winter")
        let next = app.buttons["templates.next"]
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        XCTAssertLessThanOrEqual(next.frame.maxY, app.buttons["Done"].firstMatch.frame.minY)
        XCTAssertTrue(next.isHittable)
        next.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let field = app.textFields["templates.weight.goblet squat"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Winter")).firstMatch.exists)
        tap("BackButton")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Winter")
        XCTAssertTrue(next.wait(for: \.isHittable, toEqual: true, timeout: 5))
        tap("templates.next")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("25")
        tap("Done")
        tap("templates.create")
        see("New strength program · Not created yet")
        tap("Create program")
        see("Winter")
        app.expandWorkoutDay()
        see("Set 1 · 25 lb × 12")
        app.terminate()
        launch()
        app.expandWorkoutDay()
        see("Set 1 · 25 lb × 12")
    }

    func testMobilityAlongsideStrength() {
        launch()
        tap("workout.newProgram")
        app.textFields["Program name"].tap()
        app.textFields["Program name"].typeText("Strength")
        tap("Next: edit program")
        tap("Create program")
        see("Week 1 of 6")
        tap("workout.programs")
        tap("New program")
        tap("From a template")
        tap("strength + cardio, 5 days")
        XCTAssertTrue(app.textFields["templates.weight.dumbbell back squat"].waitForExistence(timeout: 5))
        tap("templates.back")
        tap("templates.programs")
        tap("templates.gear")
        tap("No Equipment")
        let mobility = app.buttons["templates.pick.mobility-3"]
        for _ in 0..<5 where !mobility.exists || !mobility.isHittable { app.swipeUp(velocity: .slow) }
        tap("templates.pick.mobility-3")
        let name = app.textFields["templates.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 4))
        XCTAssertEqual(name.value as? String, "mobility, 3 days")
        tap("templates.next")
        see("New mobility program · Not created yet")
        let hips = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "hips and legs", "Mobility · 6 exercises")).firstMatch
        // The extra Edit program row can leave only the Edit days heading on screen.
        if !hips.exists { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(hips.waitForExistence(timeout: 5))
        tap("Create program")
        tap("Combined")
        see("Week 1 of 6")
        see("Week 1 of 4")
        app.terminate()
        launch()
        see("Current mobility program")
        see("Current strength program")
    }

    func testHotelRoomCancelStartFinishAndRepeat() {
        launch()
        tap("workout.oneOff")
        tap("templates.workouts")
        tap("templates.gear")
        tap("No Equipment")
        tap("templates.pick.hotel-room")
        see("No equipment needed")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == 'Superset'")).count, 3)
        tap("BackButton")
        tap("templates.cancel")
        tap("templates.workouts")
        tap("templates.gear")
        tap("No Equipment")
        tap("templates.pick.hotel-room")
        tap("templates.use")
        see("A1 · push-up")
        // The template's guidance stays with the workout: two lines, or all of it.
        let notes = app.buttons["workout.dayNotes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(notes.label.contains("do a pair back to back, then rest."), notes.label)
        XCTAssertEqual(notes.value as? String, "Collapsed")
        XCTAssertTrue(app.buttons["Log set"].isHittable)
        let short = notes.frame.height
        let open = NSPredicate(format: "identifier == 'workout.dayNotes' AND value == 'Expanded'")
        notes.tap()
        XCTAssertTrue(app.buttons.matching(open).firstMatch.waitForExistence(timeout: 4))
        XCTAssertGreaterThan(notes.frame.height, short)
        notes.tap()
        XCTAssertTrue(app.buttons.matching(open).firstMatch.waitForNonExistence(timeout: 4))
        tap("Log set")
        see("A2 · split squat")
        app.terminate()
        launch()
        see("A2 · split squat")
        XCTAssertTrue(notes.exists)
        tap("Workout options")
        tap("Finish early")
        tap("Finish and skip")
        tap("workout.oneOff")
        let earlier = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "hotel room")).firstMatch
        XCTAssertTrue(earlier.waitForExistence(timeout: 5))
        earlier.tap()
        see("A1 · push-up")
    }
}

extension BuiltinTemplateTests {
    func testSavedTemplateDayFilterAndEditedNameSurviveSourceSwitch() {
        launch(["-testBackupFiles", "-resultsFile"])
        tap("home.backups")
        tap("Restore from Files")
        let owner = app.switches["backup.owner"].firstMatch
        XCTAssertTrue(app.buttons["Restore records"].waitForExistence(timeout: 5))
        if !owner.exists || !owner.isHittable || owner.frame.maxY > app.buttons["Restore records"].frame.minY - 16 {
            app.swipeUp()
        }
        owner.switches.firstMatch.tap()
        tap("Restore records")
        app.alerts["Restore to this iPhone?"].buttons["Restore"].tap()
        see("backup.restored")
        tap("Done")
        tap("workout.programs")
        tap("New program")
        tap("From a template")
        tap("Summer")
        tap("templates.programs")
        tap("templates.days")
        tap("1 day")
        let saved = app.buttons["templates.saved.74"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertTrue(saved.label.contains("Summer") && saved.label.contains("1 day"), saved.label)
        tap("templates.level")
        tap("Advanced")
        tap("templates.gear")
        tap("Dumbbells")
        XCTAssertFalse(app.staticTexts["templates.empty"].exists)
        tap("templates.saved.74")
        let name = app.textFields["templates.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 4))
        XCTAssertEqual(name.value as? String, "Summer")
        tap("templates.days")
        tap("3 days")
        XCTAssertFalse(saved.exists)
        XCTAssertFalse(app.buttons["templates.next"].isEnabled)
        tap("templates.clear")
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.5)).tap()
        name.typeText(" Camp")
        tap("Done")
        tap("templates.gear")
        tap("Dumbbells")
        // The row can rest behind the Next bar, which would take the tap.
        let builtIn = app.buttons["templates.pick.dumbbell-full-body-3"], next = app.buttons["templates.next"]
        for _ in 0..<4 where !builtIn.exists || builtIn.frame.maxY > next.frame.minY { app.swipeUp(velocity: .slow) }
        tap("templates.pick.dumbbell-full-body-3")
        XCTAssertEqual(name.value as? String, "Summer Camp")
        tap("templates.saved.74")
        XCTAssertEqual(name.value as? String, "Summer Camp")
        tap("templates.next")
        see("New strength program · Not created yet")
        see("Summer Camp")
        // The program editor row can put the draft's days below the visible list.
        let day = app.buttons["Lift"]
        if !day.exists || !day.isHittable { app.swipeUp() }
        tap("Lift")
        app.swipeUp()
        see("Press")
    }

    func testShortcutClearsSuggestedWeightAndSkipsAll() {
        launch()
        tap("workout.newProgram")
        tap("From a template")
        let shortcut = "strength + cardio, 5 days"
        tap(shortcut)
        let first = app.textFields["templates.weight.dumbbell back squat"]
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        tap("templates.back")
        tap("Next: start weights")
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        first.tap()
        first.typeText("20")
        tap("templates.create")
        tap("Create program")
        app.expandWorkoutDay()
        see("Set 1 · 20 lb × 12")
        let start = app.buttons["Start strength a"]
        for _ in 0..<6 where !start.isHittable { app.swipeUp(velocity: .slow) }
        tap("Start strength a")
        XCTAssertFalse(app.buttons["workout.dayNotes"].exists)
        tap("Log set")
        see("1 of 19 sets logged")
        tap("Workout options")
        tap("Finish early")
        tap("Finish and skip")
        tap("workout.programs")
        tap("New program")
        tap("From a template")
        tap(shortcut)
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertEqual(first.value as? String, "25")
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        first.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2))
        tap("Done")
        XCTAssertEqual(first.value as? String, "Blank")
        let second = app.textFields["templates.weight.overhead press"]
        second.tap()
        second.typeText("30")
        tap("templates.create")
        tap("Create program")
        tap("Create and make current")
        app.expandWorkoutDay()
        see("Set 1 · 12 reps")
        see("Set 1 · 30 lb × 12")
        XCTAssertFalse(app.staticTexts["Set 1 · 25 lb × 12"].exists)
        tap("workout.programs")
        tap("New program")
        tap("From a template")
        tap(shortcut)
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertEqual(first.value as? String, "25")
        second.tap()
        second.typeText("40")
        let skip = app.buttons["templates.blank"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 4))
        let done = app.buttons["Done"].firstMatch
        let next = app.buttons["templates.create"]
        XCTAssertTrue(done.isHittable)
        XCTAssertTrue(next.isHittable)
        XCTAssertTrue(skip.isHittable)
        XCTAssertGreaterThanOrEqual(skip.frame.height, 44 - 1e-9)
        XCTAssertLessThanOrEqual(next.frame.maxY, skip.frame.minY)
        XCTAssertLessThanOrEqual(skip.frame.maxY, keyboard.frame.minY)
        XCTAssertFalse(skip.frame.intersects(done.frame))
        XCTAssertFalse(next.frame.intersects(done.frame))
        tap("templates.blank")
        tap("Create program")
        tap("Create and make current")
        app.expandWorkoutDay()
        see("Set 1 · 12 reps")
        XCTAssertFalse(app.staticTexts["Set 1 · 25 lb × 12"].exists)
        XCTAssertFalse(app.staticTexts["Set 1 · 40 lb × 12"].exists)
    }
}
