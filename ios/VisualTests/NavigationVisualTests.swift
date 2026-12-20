import UIKit
import XCTest

@MainActor
final class NavigationVisualTests: XCTestCase {
    func testScreenshots() throws { try matrix(audit: false) }
    func testAccessibility() throws { try matrix(audit: true) }

    func testMuscleScreenshots() throws { try matrix(audit: false, squat: true) }
    func testMuscleAccessibility() throws { try matrix(audit: true, squat: true) }

    private func matrix(audit: Bool, squat: Bool = false) throws {
        continueAfterFailure = audit
        XCUIDevice.shared.orientation = .portrait
        for mode in ["dark", "light"] {
            let fixture = ControlsFixture()
            let app = fixture.app
            app.launchEnvironment["NAVIGATION_MODE"] = mode
            app.launchEnvironment["TZ"] = "America/New_York"
            app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
            app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
            let empty = UUID().uuidString

            // Seed the real store once at standard size. Reopen at each
            // requested text size so the keyboard cannot affect scroll state.
            fixture.open(.empty, exercise: squat ? "dumbbell back squat" : "Press")
            for _ in 1...3 { fixture.tap("workout.log") }
            fixture.tap("Finish workout")
            XCTAssertTrue(app.buttons["home.backups"].waitForExistence(timeout: 6))
            let logged = try XCTUnwrap(app.launchEnvironment["WORKOUT_TEST_ID"])
            app.terminate()

            for size in ["default", "large"] {
                for page in squat ? ["progress"] : ["workout", "progress", "calendar", "account", "timers"] {
                    let name = "navigation-\(page)-\(mode)-\(size)"
                    try XCTContext.runActivity(named: name) { activity in
                        defer { app.terminate() }
                        let history = page == "progress" || page == "calendar"
                        app.launchEnvironment["WORKOUT_TEST_ID"] = history ? logged : empty
                        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                            "-UIPreferredContentSizeCategoryName", size == "large" ? "UICTContentSizeCategoryAccessibilityM" : "UICTContentSizeCategoryL"]
                        app.launch()
                        XCTAssertTrue(app.buttons["home.backups"].waitForExistence(timeout: 8))
                        XCTAssertEqual(app.staticTexts["home.title"].value as? String, "Network guard active")
                        #if NAVIGATION_BASELINE
                        if history { fixture.tap("History") }
                        if page == "account" { fixture.tap("home.backups") }
                        if page == "timers" { fixture.tap("Timers") }
                        #else
                        if page == "timers" { fixture.tap("workout.timers") }
                        else { fixture.tap("tab." + page) }
                        #endif
                        switch page {
                        case "workout":
                            #if NAVIGATION_BASELINE
                            XCTAssertTrue(app.staticTexts["New program"].waitForExistence(timeout: 5))
                            #else
                            XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 5))
                            #endif
                        case "progress":
                            #if NAVIGATION_BASELINE
                            XCTAssertTrue(app.staticTexts["1 workout this month"].waitForExistence(timeout: 6))
                            app.swipeUp()
                            app.swipeUp()
                            #endif
                            #if MUSCLE_MAP
                            let readout = app.staticTexts["muscles.readout"]
                            XCTAssertTrue(readout.waitForExistence(timeout: 6))
                            if squat { XCTAssertEqual(readout.label, "Most: glutes, quads · 3 sets") }
                            #else
                            XCTAssertTrue(app.staticTexts["Exercise history · All dates"].waitForExistence(timeout: 6))
                            #endif
                        case "calendar":
                            XCTAssertTrue(app.staticTexts["1 workout this month"].waitForExistence(timeout: 6))
                        case "account":
                            #if NAVIGATION_BASELINE
                            XCTAssertTrue(app.buttons["Restore from Files"].waitForExistence(timeout: 5))
                            #else
                            XCTAssertTrue(app.buttons["account.backups"].waitForExistence(timeout: 5))
                            #endif
                        default:
                            #if NAVIGATION_BASELINE
                            XCTAssertTrue(app.buttons["Close timers"].waitForExistence(timeout: 5))
                            #else
                            XCTAssertTrue(app.buttons["timers.back"].waitForExistence(timeout: 5))
                            #endif
                        }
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
