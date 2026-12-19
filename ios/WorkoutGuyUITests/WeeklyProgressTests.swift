import XCTest

@MainActor
final class WeeklyProgressTests: XCTestCase {
    private let fixture = ControlsFixture()
    private var app: XCUIApplication { fixture.app }

    func testEmptyChartCanSelectAndReturnToCurrentWeek() {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        fixture.tap("tab.progress")
        let totals = app.staticTexts["weekly.totals"]
        XCTAssertTrue(totals.waitForExistence(timeout: 5))
        XCTAssertEqual(totals.label, "0 workouts · 0 sets · 0m")
        XCTAssertEqual(app.staticTexts["weekly.streak"].label, "No streak yet")
        XCTAssertEqual(app.staticTexts["heading.progress"].label, "Progress")
        XCTAssertEqual(app.staticTexts["muscles.heading"].label, "Muscles")
        XCTAssertEqual(app.staticTexts.matching(identifier: "heading.progress").count, 1)
        XCTAssertFalse(app.buttons["weekly.later"].isEnabled)
        let chart = app.descendants(matching: .any)["weekly.chart"]
        XCTAssertTrue(chart.isHittable)
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["weekly.date"].wait(for: \.label, toEqual: "Week of Oct 25", timeout: 4))
        XCTAssertFalse(app.buttons["weekly.earlier"].isEnabled)
        fixture.tap("weekly.later")
        XCTAssertEqual(app.staticTexts["weekly.date"].label, "Week of Nov 1")
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["weekly.date"].wait(for: \.label, toEqual: "Week of Jan 10", timeout: 4))
        let left = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.5))
        let right = chart.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5))
        right.press(forDuration: 0.1, thenDragTo: left)
        XCTAssertTrue(app.staticTexts["weekly.date"].wait(for: \.label, toEqual: "Week of Oct 25", timeout: 4))
        fixture.tap("muscles.history")
        XCTAssertTrue(app.staticTexts["progress.empty"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    func testWeeklyMeasuresSelectionAndReopen() {
        continueAfterFailure = false
        fixture.open(.empty, exercise: "Press")
        for _ in 1...3 { fixture.tap("workout.log") }
        fixture.tap("Finish workout")
        app.terminate()
        app.launch()
        fixture.tap("tab.progress")
        let totals = app.staticTexts["weekly.totals"]
        XCTAssertTrue(totals.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["weekly.streak"].label, "1 week in a row")
        XCTAssertEqual(totals.label, "1 workout · 3 sets · 0m")
        fixture.tap("weekly.earlier")
        XCTAssertEqual(totals.label, "0 workouts · 0 sets · 0m")
        for measure in ["sets", "time", "workouts"] {
            let id = "weekly.measure." + measure
            fixture.tap(id)
            XCTAssertTrue(app.buttons[id].isSelected)
            XCTAssertEqual(app.descendants(matching: .any)["weekly.chart"].label,
                           "\(measure.capitalized) per week, last 12 weeks")
            XCTAssertEqual(app.staticTexts["weekly.date"].label, "Week of Jan 3")
        }
        for (item, value) in [("workouts", "1"), ("sets", "3"), ("time", "0m")] {
            XCTAssertEqual(app.descendants(matching: .any)["weekly.tile." + item].value as? String, value)
        }
        fixture.tap("weekly.later")
        XCTAssertEqual(totals.label, "1 workout · 3 sets · 0m")
        XCTAssertEqual(app.staticTexts["muscles.week"].label, "This Week")
    }
}
