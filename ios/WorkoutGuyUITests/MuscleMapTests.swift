import XCTest

@MainActor
final class MuscleMapTests: XCTestCase {
    private let fixture = ControlsFixture()
    private var app: XCUIApplication { fixture.app }
    private var readout: XCUIElement { app.staticTexts["muscles.readout"] }

    private func squatWeek() {
        continueAfterFailure = false
        fixture.open(.empty, exercise: "dumbbell back squat")
        for _ in 1...3 { fixture.tap("workout.log") }
        fixture.tap("Finish workout")
        XCTAssertTrue(app.buttons["tab.progress"].waitForExistence(timeout: 6))
        fixture.tap("tab.progress")
        expect("Most: glutes, quads · 3 sets")
    }

    private func expect(_ text: String, line: UInt = #line) {
        XCTAssertTrue(readout.wait(for: \.label, toEqual: text, timeout: 5), text, line: line)
    }

    private func hit(_ view: String, _ x: Double, _ y: Double) {
        let figure = app.images["muscles." + view]
        let bottom = app.buttons["tab.progress"].frame.minY
        for _ in 0..<3 where figure.frame.maxY > bottom { app.swipeUp(velocity: .slow) }
        for _ in 0..<3 where figure.frame.minY < app.staticTexts["heading.progress"].frame.maxY {
            app.swipeDown(velocity: .slow)
        }
        XCTAssertTrue(figure.isHittable)
        figure.coordinate(withNormalizedOffset: CGVector(dx: x/100, dy: y/200)).tap()
    }

    func testMuscleFiguresRowsAndWeekSelection() {
        squatWeek()
        let quads = app.buttons["muscles.group.quads"]
        let hamstrings = app.buttons["muscles.group.hamstrings"]
        hit("front", 36, 112.5)
        expect("Quads · 3 sets · today · dumbbell back squat")
        XCTAssertTrue(quads.isSelected)
        hit("front", 64, 112.5)
        expect("Most: glutes, quads · 3 sets")
        hit("back", 35, 129)
        expect("Hamstrings · 0 sets · not yet")
        XCTAssertTrue(hamstrings.isSelected)
        XCTAssertGreaterThanOrEqual(hamstrings.frame.height, 44 - 0.001)
        hit("back", 50, 14)
        expect("Most: glutes, quads · 3 sets")
        fixture.tap("muscles.earlier")
        expect("No sets last week yet")
        XCTAssertEqual(quads.value as? String, "0 sets")
        XCTAssertFalse(hamstrings.isSelected)
        fixture.tap("muscles.later")
        expect("Most: glutes, quads · 3 sets")
        XCTAssertFalse(app.buttons["muscles.later"].isEnabled)
        quads.tap()
        expect("Quads · 3 sets · today · dumbbell back squat")
        hamstrings.tap()
        expect("Hamstrings · 0 sets · not yet")
        XCTAssertFalse(quads.isSelected)
        hamstrings.tap()
        expect("Most: glutes, quads · 3 sets")
    }

    func testMuscleDayAndWeekChangeWhileOpen() {
        squatWeek()
        app.terminate()
        app.launchArguments.append("-advanceMuscleDay")
        app.launch()
        fixture.tap("tab.progress")
        expect("Most: glutes, quads · 3 sets")
        hit("front", 64, 112.5)
        expect("Quads · 3 sets · today · dumbbell back squat")
        fixture.tap("Next day")
        expect("Quads · 3 sets · yesterday · dumbbell back squat")
        fixture.tap("Next day")
        expect("No sets this week yet")
        XCTAssertEqual(app.staticTexts["weekly.totals"].label, "0 workouts · 0 sets · 0m")
        XCTAssertEqual(app.staticTexts["weekly.streak"].label, "1 week in a row")
        XCTAssertEqual(app.staticTexts["weekly.date"].label, "Week of Jan 17")
        XCTAssertFalse(app.buttons["muscles.group.quads"].isSelected)
        XCTAssertEqual(app.buttons["muscles.group.quads"].value as? String, "0 sets, Last trained 2 days ago")
        fixture.tap("muscles.earlier")
        expect("Most: glutes, quads · 3 sets")
        hit("front", 64, 112.5)
        expect("Quads · 3 sets · dumbbell back squat")
        fixture.tap("muscles.later")
        expect("No sets this week yet")
        fixture.tap("muscles.history")
        XCTAssertTrue(app.staticTexts["Exercise history · All dates"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    }
}
