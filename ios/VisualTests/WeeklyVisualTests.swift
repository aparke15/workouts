import XCTest

@MainActor
final class WeeklyVisualTests: XCTestCase {
    func testScreenshots() throws { try matrix(audit: false) }
    func testAccessibility() throws { try matrix(audit: true) }

    private func matrix(audit: Bool) throws {
        continueAfterFailure = audit
        XCUIDevice.shared.orientation = .portrait
        for state in ["progress", "squat", "selected", "duration"] {
            let fixture = ControlsFixture()
            let app = fixture.app
            fixture.open(.empty, exercise: state == "squat" ? "dumbbell back squat" : "Press")
            for _ in 1...3 { fixture.tap("workout.log") }
            fixture.tap("Finish workout")
            XCTAssertTrue(app.textFields["Program name"].waitForExistence(timeout: 6))
            app.terminate()
            for mode in ["dark", "light"] {
                for size in ["default", "large"] {
                    let name = "weekly-\(state)-\(mode)-\(size)"
                    try XCTContext.runActivity(named: name) { activity in
                        defer { app.terminate() }
                        app.launchEnvironment["NAVIGATION_MODE"] = mode
                        app.launchEnvironment["WEEKLY_HISTORY"] = state
                        app.launchEnvironment["WEEKLY_MAP"] = state == "squat" ? "1" : "0"
                        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                            "-UIPreferredContentSizeCategoryName", size == "large" ? "UICTContentSizeCategoryAccessibilityM" : "UICTContentSizeCategoryL"]
                        app.launch()
                        XCTAssertTrue(app.buttons["home.backups"].waitForExistence(timeout: 8))
                        XCTAssertEqual(app.staticTexts["home.title"].value as? String, "Network guard active")
                        fixture.tap("tab.progress")
                        let readout = app.staticTexts["muscles.readout"]
                        XCTAssertTrue(readout.waitForExistence(timeout: 6))
                        if state == "squat" { XCTAssertEqual(readout.label, "Most: glutes, quads · 3 sets") }
                        #if WEEKLY_CHART
                        if state == "squat" {
                            for side in ["front", "back"] {
                                let figure = app.images["muscles." + side]
                                XCTAssertTrue(figure.wait(for: \.isHittable, toEqual: true, timeout: 5))
                                XCTAssertGreaterThanOrEqual(figure.frame.minY, app.staticTexts["heading.progress"].frame.maxY)
                                XCTAssertLessThanOrEqual(figure.frame.maxY, app.buttons["tab.progress"].frame.minY)
                            }
                        }
                        if state == "duration" {
                            fixture.tap("weekly.measure.time")
                            XCTAssertEqual(app.staticTexts["weekly.totals"].label, "1 workout · 3 sets · 1h 15m")
                        }
                        if state == "selected" {
                            fixture.tap("weekly.measure.time")
                            fixture.tap("weekly.earlier")
                            fixture.tap("weekly.earlier")
                            XCTAssertEqual(app.staticTexts["weekly.totals"].label, "3 workouts · 9 sets · 1h 15m")
                        }
                        #endif
                        if audit {
                            try app.performAccessibilityAudit()
                        } else {
                            try capture(name, activity: activity)
                        }
                    }
                }
            }
        }
    }

    private func capture(_ name: String, activity: XCTActivity) throws {
        let screen = XCUIScreen.main
        var previous = screen.screenshot()
        for _ in 0..<8 {
            let shot = screen.screenshot()
            if shot.pngRepresentation == previous.pngRepresentation {
                let image = try XCTUnwrap(shot.image.cgImage)
                XCTAssertEqual(image.width, 1170)
                XCTAssertEqual(image.height, 2532)
                let attachment = XCTAttachment(data: shot.pngRepresentation, uniformTypeIdentifier: "public.png")
                attachment.name = name
                attachment.lifetime = .keepAlways
                activity.add(attachment)
                return
            }
            previous = shot
        }
        XCTFail("Unstable frame for \(name)")
    }
}
