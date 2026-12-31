import XCTest

@MainActor
final class GuideTests: XCTestCase {
    func testProgressGuideReturnsToExpandedExercise() {
        continueAfterFailure = false
        let fixture = ControlsFixture()
        let app = fixture.app
        let name = "dumbbell back squat"
        fixture.open(.empty, exercise: name)
        for _ in 1...3 { fixture.tap("workout.log") }
        fixture.tap("Finish workout")
        fixture.tap("tab.progress")
        fixture.tap("muscles.history")
        fixture.tap("history.exercise.\(name)")
        let action = "guide.progress.\(name)"
        fixture.tap(action)
        XCTAssertTrue(app.staticTexts["guide.name"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["guide.name"].label, name)
        let play = app.buttons["demo.play"]
        for _ in 0..<5 where !play.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(play.isHittable)
        play.tap()
        let toggle = app.buttons["demo.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 15))
        if !toggle.isHittable { app.swipeUp(velocity: .slow) }
        let initial = toggle.label
        XCTAssertTrue(["Pause demo", "Resume demo"].contains(initial), initial)
        toggle.tap()
        XCTAssertTrue(toggle.wait(for: \.label, toEqual: initial == "Pause demo" ? "Resume demo" : "Pause demo", timeout: 5))
        fixture.tap("guide.done")
        XCTAssertTrue(app.staticTexts["guide.name"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons[action].wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    func testOfflineLoggerGuidePreservesDraftAndCancelsExternalSearch() {
        continueAfterFailure = false
        let fixture = ControlsFixture()
        let app = fixture.app
        fixture.open(.empty, exercise: "dumbbell back squat")
        XCTAssertFalse(app.staticTexts["guide.name"].exists)
        fixture.tap("workout.log")
        let second = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Set 2 '")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        fixture.enter("actual.weight", "42.5")
        fixture.tap("Done")
        let guide = app.buttons["guide.workout"]
        if !guide.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        guide.tap()
        XCTAssertTrue(app.staticTexts["guide.name"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["guide.name"].label, "dumbbell back squat")
        XCTAssertEqual(app.staticTexts["guide.setup"].label, "Set up")
        XCTAssertEqual(app.staticTexts["guide.steps"].label, "Do it")
        XCTAssertTrue(app.staticTexts["guide.steps.0"].label.hasPrefix("Step 1."))
        let search = app.buttons["guide.search"]
        for _ in 0..<6 where !search.isHittable { app.swipeUp() }
        XCTAssertEqual(app.staticTexts["guide.cues"].label, "Cues")
        XCTAssertEqual(app.staticTexts["guide.mistakes"].label, "Mistakes")
        XCTAssertEqual(app.staticTexts["guide.muscles"].label, "Mainly quads, glutes · Also adductors")
        XCTAssertTrue(search.isHittable)
        search.tap()
        let alert = app.alerts["Open an external search?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.buttons["Open search"].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(search.exists && search.isHittable, "The guide lost its place")
        fixture.tap("guide.done")
        XCTAssertTrue(app.staticTexts["guide.name"].waitForNonExistence(timeout: 5))
        app.swipeDown()
        XCTAssertEqual(app.textFields["actual.weight"].value as? String, "42.5")
        XCTAssertTrue(app.staticTexts["1 of 3 sets logged"].exists)
        fixture.tap("workout.log")
        app.swipeDown()
        XCTAssertTrue(app.staticTexts["2 of 3 sets logged"].waitForExistence(timeout: 5))
    }
}
