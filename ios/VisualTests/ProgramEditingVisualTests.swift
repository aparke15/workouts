import UIKit
import XCTest

@MainActor
final class ProgramEditingVisualTests: XCTestCase {
    func testScreenshots() throws { try matrix(audit: false) }
    func testAccessibility() throws { try matrix(audit: true) }

    private func matrix(audit: Bool) throws {
        continueAfterFailure = audit
        XCUIDevice.shared.orientation = .portrait
        for mode in ["dark", "light"] {
            for size in ["default", "large"] {
                for state in ["current", "weeks", "future", "long", "editor", "day"] {
                    let name = "program-\(state)-\(mode)-\(size)"
                    try XCTContext.runActivity(named: name) { activity in
                        let app = XCUIApplication()
                        defer { app.terminate() }
                        app.launchEnvironment["NAVIGATION_MODE"] = mode
                        app.launchEnvironment["PROGRAM_FIXTURE"] = state
                        app.launchEnvironment["TZ"] = "America/New_York"
                        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
                        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
                        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
                        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                            "-UIPreferredContentSizeCategoryName", size == "large" ? "UICTContentSizeCategoryAccessibilityM" : "UICTContentSizeCategoryL"]
                        app.launch()
                        XCTAssertTrue(app.buttons["home.backups"].waitForExistence(timeout: 8))
                        XCTAssertEqual(app.staticTexts["home.title"].value as? String, "Network guard active")
                        let weeks = state == "long" ? 104 : 6
                        XCTAssertTrue(app.staticTexts["Week 1 of \(weeks)"].waitForExistence(timeout: 6))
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

    private func navigate(_ app: XCUIApplication, to state: String) {
        #if PROGRAM_EDITING
        let choose = app.buttons["week.strength.choose"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        switch state {
        case "weeks", "long", "future":
            reveal(choose, in: app)
            choose.tap()
            let first = app.buttons["week.pick.1"]
            XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertTrue(first.isSelected)
            if state == "future" {
                app.buttons["week.pick.3"].tap()
                XCTAssertTrue(first.waitForNonExistence(timeout: 4))
                XCTAssertEqual(choose.label, "Week 3")
                XCTAssertTrue(app.staticTexts["Week 1 of 6"].exists)
            }
        case "editor", "day":
            let edit = app.buttons["program.edit.strength"]
            reveal(edit, in: app)
            edit.tap()
            XCTAssertTrue(app.textFields["edit.name"].waitForExistence(timeout: 6))
            if state == "day" {
                let day = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'edit.day.' AND label == 'Edit strength a'")).firstMatch
                reveal(day, in: app)
                day.tap()
                XCTAssertTrue(app.textFields["edit.day.name"].waitForExistence(timeout: 5))
                XCTAssertEqual(app.textFields["edit.day.name"].value as? String, "strength a")
            }
        default:
            XCTAssertEqual(choose.label, "Week 1, this week")
        }
        #else
        // Earlier revisions offered a program list and a day preview, with no picker or editor.
        if state == "editor" {
            app.buttons["workout.programs"].tap()
            XCTAssertTrue(app.buttons["New program"].waitForExistence(timeout: 6))
        } else if state == "day" {
            let day = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'workout.preview.'")).firstMatch
            reveal(day, in: app)
            day.tap()
            XCTAssertEqual(day.value as? String, "Expanded")
        }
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
