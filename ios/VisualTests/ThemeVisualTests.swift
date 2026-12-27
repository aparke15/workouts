import UIKit
import XCTest

/// Theme captures (#123). theme.py seeds the synthetic settings row from
/// THEME_FIXTURE. No appearance is forced: each theme sets its own.
@MainActor
final class ThemeVisualTests: XCTestCase {
    static let states = ["list", "light", "system", "editor", "warning", "account"]

    func testScreenshots() throws { try matrix(audit: false) }
    func testAccessibility() throws { try matrix(audit: true) }

    private func fixture(_ state: String) -> String {
        switch state {
        case "light": "paper"
        case "system": "system"
        case "editor", "account": "custom"
        default: "default"
        }
    }

    private func matrix(audit: Bool) throws {
        continueAfterFailure = audit
        XCUIDevice.shared.orientation = .portrait
        for size in ["default", "large"] {
            for state in Self.states {
                let name = "theme-\(state)-\(size)"
                try XCTContext.runActivity(named: name) { activity in
                    let app = XCUIApplication()
                    defer { app.terminate() }
                    app.launchEnvironment["THEME_SCREEN"] = state
                    app.launchEnvironment["THEME_FIXTURE"] = fixture(state)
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

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !element.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable)
    }

    private func navigate(_ app: XCUIApplication, to state: String) {
        app.buttons["tab.account"].tap()
        let entry = app.buttons["account.theme"]
        reveal(entry, in: app)
        if state == "account" {
            XCTAssertEqual(entry.value as? String, "Custom")
            XCTAssertTrue(entry.isHittable)
            return
        }
        entry.tap()
        XCTAssertTrue(app.buttons["theme.done"].waitForExistence(timeout: 6))
        let current = app.descendants(matching: .any).matching(identifier: "theme.current").firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        switch state {
        case "light":
            XCTAssertEqual(current.label, "Current theme, Paper")
            XCTAssertTrue(app.buttons["theme.scheme.light"].isSelected)
        case "system":
            XCTAssertEqual(current.label, "Current theme, System")
        case "editor", "warning":
            let edit = app.buttons["theme.custom.edit"]
            reveal(edit, in: app)
            edit.tap()
            let base = app.textFields["theme.custom.base.hex"]
            XCTAssertTrue(base.waitForExistence(timeout: 5))
            if state == "warning" {
                for (key, value) in [("base", "#777777"), ("ink", "#888888")] {
                    let field = app.textFields["theme.custom.\(key).hex"]
                    let old = field.value as? String ?? ""
                    field.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.5)).tap()
                    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + value)
                }
                app.buttons["Done"].firstMatch.tap()
                XCTAssertTrue(app.staticTexts["theme.custom.check"].label.hasPrefix("Text is hard to read"))
            } else {
                XCTAssertEqual(base.value as? String, "#0b1220")
            }
            // Show the preview and the readability line.
            let check = app.staticTexts["theme.custom.check"]
            reveal(check, in: app)
            if state == "warning" {
                // A hittable label may still have lines below the fold.
                // Show the entire explanation with the disabled save action.
                app.swipeUp()
                XCTAssertTrue(app.buttons["theme.custom.reset"].isHittable)
                XCTAssertFalse(app.buttons["theme.custom.use"].isEnabled)
                XCTAssertTrue(check.isHittable)
            }
        default:
            XCTAssertEqual(current.label, "Current theme, Midnight")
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
