import UIKit
import XCTest

/// Final UI polish captures (#123). polish.py seeds the synthetic settings
/// row from THEME_FIXTURE and THEME_CUSTOM. No appearance is forced: each
/// theme sets its own, and System follows the simulator, which polish.sh
/// runs once light and once dark (POLISH_APPEARANCE).
@MainActor
final class PolishVisualTests: XCTestCase {
    /// A built-in default, System, a distinctive preset and the boundary
    /// palettes of ios/scripts/theme-presentation.test.ts.
    static let themes: [(name: String, fixture: String, custom: String?)] = [
        ("midnight", "default", nil),
        ("system", "system", nil),
        ("wheat", "wheat", nil),
        ("floor", "custom", ##"{"base":"#ffffff","ink":"#767676","accent":"#949494"}"##),
        ("gray", "custom", ##"{"base":"#777777","ink":"#000000","accent":"#ffffff"}"##),
        ("hues", "custom", ##"{"base":"#c00d4f","ink":"#0cfece","accent":"#ffffff"}"##),
        ("red", "custom", ##"{"base":"#121323","ink":"#e7e1d7","accent":"#f87171"}"##),
    ]
    static let states = ["home", "progress", "account", "themes", "backups"]

    func testScreenshots() throws { try matrix(audit: false) }
    func testAccessibility() throws { try matrix(audit: true) }

    private func matrix(audit: Bool) throws {
        continueAfterFailure = audit
        XCUIDevice.shared.orientation = .portrait
        let appearance = ProcessInfo.processInfo.environment["POLISH_APPEARANCE"] ?? "light"
        for size in ["default", "large"] {
            for theme in Self.themes {
                for state in Self.states {
                    let name = "polish-\(appearance)-\(theme.name)-\(state)-\(size)"
                    try XCTContext.runActivity(named: name) { activity in
                        let app = XCUIApplication()
                        defer { app.terminate() }
                        app.launchEnvironment["THEME_SCREEN"] = state
                        app.launchEnvironment["THEME_FIXTURE"] = theme.fixture
                        if let custom = theme.custom { app.launchEnvironment["THEME_CUSTOM"] = custom }
                        app.launchEnvironment["TZ"] = "America/New_York"
                        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
                        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
                        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
                        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                            "-UIPreferredContentSizeCategoryName",
                            size == "large" ? "UICTContentSizeCategoryAccessibilityM" : "UICTContentSizeCategoryL"]
                        app.launch()
                        XCTAssertTrue(app.buttons["home.backups"].waitForExistence(timeout: 8))
                        XCTAssertEqual(app.staticTexts["home.title"].value as? String, "Network guard active")
                        navigate(app, to: state)
                        try capture(name, in: app, activity: activity)
                        // No filters: system-drawn controls are audited with the rest.
                        if audit { try app.performAccessibilityAudit() }
                        if state == "backups" {
                            // At large sizes the Form creates this row only after scrolling.
                            // Keep the screenshot and audit at the top of the sheet.
                            let programs = app.buttons["backup.programFiles"]
                            reveal(programs, in: app)
                            XCTAssertTrue(programs.waitForExistence(timeout: 6))
                        }
                    }
                }
            }
        }
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !element.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable)
    }

    private func navigate(_ app: XCUIApplication, to state: String) {
        switch state {
        case "home":
            break
        case "progress":
            app.buttons["tab.progress"].tap()
            XCTAssertTrue(app.staticTexts["heading.progress"].waitForExistence(timeout: 5))
        case "backups":
            app.buttons["home.backups"].tap()
            XCTAssertTrue(app.navigationBars["Backups"].waitForExistence(timeout: 6))
            XCTAssertTrue(app.buttons["Export to Files"].wait(for: \.isEnabled, toEqual: true, timeout: 6))
        default:
            app.buttons["tab.account"].tap()
            let entry = app.buttons["account.theme"]
            reveal(entry, in: app)
            guard state == "themes" else { return }
            entry.tap()
            XCTAssertTrue(app.buttons["theme.done"].waitForExistence(timeout: 6))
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
