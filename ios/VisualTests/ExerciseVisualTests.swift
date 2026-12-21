import UIKit
import XCTest

@MainActor
final class ExerciseVisualTests: XCTestCase {
    func testScreenshots() throws { try matrix(audit: false) }
    func testAccessibility() throws { try matrix(audit: true) }

    private func matrix(audit: Bool) throws {
        continueAfterFailure = audit
        XCUIDevice.shared.orientation = .portrait
        for mode in ["dark", "light"] {
            for size in ["default", "large"] {
                for state in ["list", "squat", "volume", "hold", "rounds", "long", "warm"] {
                    let name = "exercise-\(state)-\(mode)-\(size)"
                    try XCTContext.runActivity(named: name) { activity in
                        let app = XCUIApplication()
                        defer { app.terminate() }
                        app.launchEnvironment["NAVIGATION_MODE"] = mode
                        app.launchEnvironment["HISTORY_SEED"] = state == "volume" ? "squat" : state
                        app.launchEnvironment["TZ"] = "America/New_York"
                        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
                        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
                        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
                        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                            "-UIPreferredContentSizeCategoryName", size == "large" ? "UICTContentSizeCategoryAccessibilityM" : "UICTContentSizeCategoryL"]
                        app.launch()
                        XCTAssertTrue(app.buttons["home.backups"].waitForExistence(timeout: 8))
                        XCTAssertEqual(app.staticTexts["home.title"].value as? String, "Network guard active")
                        navigate(app, to: state)
                        try capture(name, in: app, activity: activity)
                        if audit { try app.performAccessibilityAudit() }
                    }
                }
            }
        }
    }

    private func navigate(_ app: XCUIApplication, to state: String) {
        app.buttons["tab.progress"].tap()
        let jump = app.buttons["muscles.history"]
        XCTAssertTrue(jump.wait(for: \.isHittable, toEqual: true, timeout: 7))
        jump.tap()
        #if EXERCISE_HISTORY
        XCTAssertTrue(app.textFields["history.search"].wait(for: \.isHittable, toEqual: true, timeout: 6))
        #endif
        guard state != "list" else { return }
        let name: String = switch state {
        case "hold": "Plank"
        case "rounds": "Morning circuit"
        case "warm": "Barbell row"
        case "long": "Slow tempo glute bridge with controlled lowering and overhead reach"
        default: "Back squat"
        }
        let row = app.buttons["history.exercise.\(name)"]
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 6))
        row.tap()
        #if EXERCISE_HISTORY
        XCTAssertTrue(app.staticTexts["history.name"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["history.name"].label, name)
        if state == "warm" {
            XCTAssertTrue(app.staticTexts["history.sessions"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.descendants(matching: .any)["history.chart"].exists)
        } else {
            if state == "volume" {
                let button = app.buttons["history.measure.volume"]
                button.tap()
                XCTAssertTrue(button.isSelected)
            }
            let readout = app.staticTexts["history.value"]
            XCTAssertTrue(readout.waitForExistence(timeout: 6))
            let value: String = switch state {
            case "volume": "1,445 kg"
            case "hold": "60 seconds"
            case "rounds": "5 rounds + 7 reps"
            case "long": "15 reps"
            default: "114 kg"
            }
            XCTAssertEqual(readout.label, value)
        }
        #else
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Week 6'")).firstMatch
            .waitForExistence(timeout: 6))
        #endif
    }

    private func capture(_ name: String, in app: XCUIApplication, activity: XCTActivity) throws {
        // On iOS 27 the home indicator can change on the first activation.
        // Require the entire frame to match across consecutive foreground visits.
        let screen = XCUIScreen.main
        var previous: Data?
        for _ in 0..<4 {
            XCUIDevice.shared.press(.home)
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            var shot = screen.screenshot()
            // Running foreground can precede the end of the system transition.
            for _ in 0..<10 {
                let next = screen.screenshot()
                if next.pngRepresentation == shot.pngRepresentation { break }
                shot = next
            }
            let data = shot.pngRepresentation
            if data == previous, screen.screenshot().pngRepresentation == data {
                let image = try XCTUnwrap(shot.image.cgImage)
                XCTAssertEqual(image.width, 1170)
                XCTAssertEqual(image.height, 2532)
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                attachment.name = name
                attachment.lifetime = .keepAlways
                activity.add(attachment)
                return
            }
            previous = data
        }
        XCTFail("Unstable frame for \(name)")
    }
}
