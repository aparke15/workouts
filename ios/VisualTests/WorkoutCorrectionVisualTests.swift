import UIKit
import XCTest

/// Correction sheets and the Undo bar in light and dark, at default and accessibility sizes.
/// Copied into a disposable export by workout_correction.py, which seeds CORRECTION_FIXTURE.
@MainActor
final class WorkoutCorrectionVisualTests: XCTestCase {
    func testScreenshots() throws { try matrix(audit: false) }
    func testAccessibility() throws { try matrix(audit: true) }

    private func matrix(audit: Bool) throws {
        continueAfterFailure = audit
        XCUIDevice.shared.orientation = .portrait
        for mode in ["dark", "light"] {
            for size in ["default", "large"] {
                for state in ["set", "settings", "notice", "history", "interval", "swap"] {
                    let name = "correction-\(state)-\(mode)-\(size)"
                    try XCTContext.runActivity(named: name) { activity in
                        let app = XCUIApplication()
                        defer { app.terminate() }
                        app.launchEnvironment["NAVIGATION_MODE"] = mode
                        app.launchEnvironment["CORRECTION_FIXTURE"] = switch state {
                        case "set": "workout"
                        case "interval": "interval"
                        case "swap": "swap"
                        case "history": "finished"
                        default: "program"
                        }
                        app.launchEnvironment["TZ"] = "America/New_York"
                        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
                        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
                        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
                        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                            "-UIPreferredContentSizeCategoryName", size == "large" ? "UICTContentSizeCategoryAccessibilityM" : "UICTContentSizeCategoryL"]
                        app.launch()
                        XCTAssertTrue(app.staticTexts["home.title"].waitForExistence(timeout: 8))
                        XCTAssertEqual(app.staticTexts["home.title"].value as? String, "Network guard active")
                        navigate(app, to: state)
                        try capture(name, in: app, activity: activity)
                        if audit { try app.performAccessibilityAudit() }
                    }
                }
            }
        }
    }

    private func reveal(_ button: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<7 where !button.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(button.isHittable)
    }

    private func first(_ prefix: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    private func navigate(_ app: XCUIApplication, to state: String) {
        switch state {
        case "swap":
            let swap = app.buttons["workout.swap"]
            XCTAssertTrue(swap.waitForExistence(timeout: 6))
            reveal(swap, in: app)
            swap.tap()
            let quick = app.buttons["swap.now.pull-up negatives"]
            XCTAssertTrue(quick.waitForExistence(timeout: 6))
            reveal(quick, in: app)
            XCTAssertEqual(quick.value as? String, "Last weight · 30 kg")
        case "set", "interval":
            XCTAssertTrue(app.staticTexts["1 of 3 sets logged"].waitForExistence(timeout: 6))
            let order = app.buttons["workout.order"]
            reveal(order, in: app)
            order.tap()
            // All three fixture rows fit together. Settle at the end before
            // opening the sheet whose translucent edge shows the list behind it.
            app.swipeUp(velocity: .fast)
            let correct = first("workout.correct.", in: app)
            reveal(correct, in: app)
            correct.tap()
            XCTAssertTrue(app.buttons["correction.save"].waitForExistence(timeout: 5))
            if state == "interval" {
                XCTAssertEqual(app.textFields["correction.rounds"].value as? String, "4")
                XCTAssertEqual(app.textFields["correction.reps"].value as? String, "2")
                XCTAssertFalse(app.buttons["correction.type"].exists)
            }
        case "settings", "notice":
            XCTAssertTrue(app.staticTexts["Week 1 of 6"].waitForExistence(timeout: 6))
            let preview = first("workout.preview.", in: app)
            reveal(preview, in: app)
            preview.tap()
            let settings = first("exercise.settings.", in: app)
            reveal(settings, in: app)
            settings.tap()
            XCTAssertTrue(app.buttons["exercise.sets.add"].waitForExistence(timeout: 5))
            if state == "notice" {
                app.buttons["exercise.sets.add"].tap()
                let week = app.buttons["Week 1 only"].firstMatch
                XCTAssertTrue(week.waitForExistence(timeout: 4))
                week.tap()
                XCTAssertTrue(app.buttons["correction.undo"].waitForExistence(timeout: 5))
            }
        default:
            XCTAssertTrue(app.staticTexts["Week 2 of 6"].waitForExistence(timeout: 6))
            let earlier = app.buttons["week.strength.earlier"]
            reveal(earlier, in: app)
            earlier.tap()
            let preview = first("workout.preview.", in: app)
            reveal(preview, in: app)
            preview.tap()
            let correct = first("week.correct.", in: app)
            reveal(correct, in: app)
            correct.tap()
            XCTAssertTrue(app.buttons["correction.save"].waitForExistence(timeout: 5))
        }
    }

    private func capture(_ name: String, in app: XCUIApplication, activity: XCTActivity) throws {
        // Require the entire frame to match across consecutive foreground visits.
        let screen = XCUIScreen.main
        var previous: Data?
        for _ in 0..<4 {
            XCUIDevice.shared.press(.home)
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            var shot = screen.screenshot()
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
