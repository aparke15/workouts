import XCTest

@MainActor
final class BuiltinTemplateTests: XCTestCase {
    private let app = XCUIApplication()
    private let scope = UUID().uuidString

    private func launch() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = scope
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let header = app.staticTexts["home.title"]
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertEqual(header.value as? String, "Network guard active")
    }

    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 6), id, line: line)
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 4), id, line: line)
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
        tap("Done")
        tap("templates.next")
        let field = app.textFields["templates.weight.goblet squat"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        tap("BackButton")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Winter")
        tap("templates.next")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("25")
        tap("Done")
        tap("templates.create")
        see("New strength program · Not created yet")
        tap("Create program")
        see("Winter")
        see("Set 1 · 25 lb × 12")
        app.terminate()
        launch()
        see("Set 1 · 25 lb × 12")
    }

    func testMobilityAlongsideStrength() {
        launch()
        app.textFields["Program name"].tap()
        app.textFields["Program name"].typeText("Strength")
        tap("Next: edit program")
        tap("Create program")
        see("Week 1 of 6")
        tap("Programs")
        tap("New program")
        browse()
        tap("templates.gear")
        tap("No Equipment")
        let mobility = app.buttons["templates.pick.mobility-3"]
        for _ in 0..<5 where !mobility.exists || !mobility.isHittable { app.swipeUp(velocity: .slow) }
        tap("templates.pick.mobility-3")
        tap("templates.next")
        see("New mobility program · Not created yet")
        let hips = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "hips and legs", "Mobility · 6 exercises")).firstMatch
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
        tap("Start one-off workout")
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
        tap("Log set")
        see("A2 · split squat")
        app.terminate()
        launch()
        see("A2 · split squat")
        tap("Workout options")
        tap("Finish early")
        tap("Finish and skip")
        tap("Start one-off workout")
        let earlier = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "hotel room")).firstMatch
        XCTAssertTrue(earlier.waitForExistence(timeout: 5))
        earlier.tap()
        see("A1 · push-up")
    }
}
