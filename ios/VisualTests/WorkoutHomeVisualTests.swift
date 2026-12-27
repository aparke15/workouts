import UIKit
import XCTest

@MainActor
final class WorkoutHomeVisualTests: XCTestCase {
    func testScreenshots() throws { try matrix(audit: false) }
    func testAccessibility() throws { try matrix(audit: true) }

    private func matrix(audit: Bool) throws {
        continueAfterFailure = audit
        XCUIDevice.shared.orientation = .portrait
        for mode in ["dark", "light"] {
            for size in ["default", "large"] {
                for page in ["program", "expanded", "empty", "timers", "account", "lineup", "builder", "new-program"] {
                    let name = "navigation-home-\(page)-\(mode)-\(size)"
                    try XCTContext.runActivity(named: name) { activity in
                        let app = XCUIApplication()
                        defer { app.terminate() }
                        app.launchEnvironment["NAVIGATION_MODE"] = mode
                        app.launchEnvironment["TZ"] = "America/New_York"
                        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
                        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
                        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
                        if ["program", "expanded", "lineup"].contains(page) {
                            app.launchEnvironment["HOME_TEMPLATE"] = "yes"
                        }
                        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                            "-UIPreferredContentSizeCategoryName", size == "large" ? "UICTContentSizeCategoryAccessibilityM" : "UICTContentSizeCategoryL"]
                        app.launch()
                        XCTAssertTrue(app.buttons["home.backups"].waitForExistence(timeout: 8))
                        XCTAssertEqual(app.staticTexts["home.title"].value as? String, "Network guard active")
                        switch page {
                        case "program", "expanded":
                            XCTAssertTrue(app.staticTexts["Week 1 of 6"].waitForExistence(timeout: 6))
                            #if WORKOUT_PREVIEWS
                            let day = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'workout.preview.'")).firstMatch
                            XCTAssertTrue(day.waitForExistence(timeout: 6))
                            XCTAssertEqual(day.value as? String, "Collapsed")
                            if page == "expanded" {
                                day.tap()
                                XCTAssertEqual(day.value as? String, "Expanded")
                            }
                            #endif
                        case "account":
                            app.buttons["tab.account"].tap()
                            XCTAssertTrue(app.buttons["account.backups"].waitForExistence(timeout: 6))
                        case "lineup":
                            app.buttons["workout.programs"].tap()
                            XCTAssertTrue(app.buttons["New program"].waitForExistence(timeout: 6))
                        case "timers", "builder":
                            app.buttons["workout.timers"].tap()
                            XCTAssertTrue(app.buttons["timers.Tabata"].waitForExistence(timeout: 6))
                            if page == "builder" {
                                app.buttons["timers.Build a HIIT timer"].tap()
                                XCTAssertTrue(app.textFields["Timer name"].waitForExistence(timeout: 6))
                            }
                        case "new-program":
                            if app.buttons["workout.newProgram"].exists { app.buttons["workout.newProgram"].tap() }
                            XCTAssertTrue(app.textFields["Program name"].waitForExistence(timeout: 6))
                        default: break
                        }
                        try capture(name, activity: activity)
                        if audit { try app.performAccessibilityAudit() }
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
