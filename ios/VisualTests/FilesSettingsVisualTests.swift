import UIKit
import XCTest

/// Account preferences, calendar marks and the spreadsheet review, on a
/// synthetic store per appearance and text size. See files_settings.sh.
@MainActor
final class FilesSettingsVisualTests: XCTestCase {
    func testScreenshots() throws { try matrix(audit: false) }
    func testAccessibility() throws { try matrix(audit: true) }

    private var states: [String] {
        #if PREFERENCES_ONLY
        ["preferences"]
        #elseif FILES_SETTINGS
        ["account", "chosen", "calendar-emoji", "calendar-color", "review"]
        #else
        ["account", "calendar"]
        #endif
    }

    private func matrix(audit: Bool) throws {
        continueAfterFailure = audit
        XCUIDevice.shared.orientation = .portrait
        for mode in ["dark", "light"] {
            for size in ["default", "large"] {
                let fixture = ControlsFixture()
                let app = fixture.app
                app.launchEnvironment["NAVIGATION_MODE"] = mode
                #if PREFERENCES_ONLY
                app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
                app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
                app.launchEnvironment["TZ"] = "America/New_York"
                app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
                #else
                // One logged workout per store, so the calendar has a mark to draw.
                fixture.open(.empty, exercise: "Press")
                for _ in 1...3 { fixture.tap("workout.log") }
                fixture.tap("Finish workout")
                XCTAssertTrue(app.buttons["home.backups"].waitForExistence(timeout: 6))
                app.terminate()
                #endif

                for state in states {
                    let name = "files-\(state)-\(mode)-\(size)"
                    try XCTContext.runActivity(named: name) { activity in
                        defer { app.terminate() }
                        app.launchEnvironment["FILES_SCREEN"] = state
                        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                            "-UIPreferredContentSizeCategoryName",
                            size == "large" ? "UICTContentSizeCategoryAccessibilityM" : "UICTContentSizeCategoryL"]
                        if state == "review" { app.launchArguments += ["-testBackupFiles", "-sheetProgramFile"] }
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

    private func button(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.buttons[id].firstMatch }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable)
    }

    private func tap(_ app: XCUIApplication, _ id: String) {
        let target = button(app, id)
        // The marks grid creates its offscreen buttons only after scrolling.
        reveal(target, in: app)
        XCTAssertTrue(target.exists || target.waitForExistence(timeout: 6), id)
        target.tap()
    }

    private func navigate(_ app: XCUIApplication, to state: String) {
        switch state {
        case "calendar":
            tap(app, "tab.calendar")
            XCTAssertTrue(app.staticTexts["1 workout this month"].waitForExistence(timeout: 6))
        case "account":
            tap(app, "tab.account")
            XCTAssertTrue(button(app, "account.backups").waitForExistence(timeout: 5))
            #if FILES_SETTINGS
            reveal(button(app, "settings.unit.lb"), in: app)
            XCTAssertFalse(button(app, "settings.unit.lb").isSelected)
            XCTAssertFalse(button(app, "settings.unit.kg").isSelected)
            #endif
        #if FILES_SETTINGS
        case "chosen":
            tap(app, "tab.account")
            tap(app, "settings.unit.kg")
            XCTAssertTrue(button(app, "settings.unit.kg").wait(for: \.isSelected, toEqual: true, timeout: 5))
            tap(app, "settings.mark.emoji.1")
            XCTAssertTrue(button(app, "settings.mark.emoji.1").wait(for: \.isSelected, toEqual: true, timeout: 5))
        case "preferences":
            tap(app, "tab.account")
            #if READ_ONLY_PREFERENCES
            for id in ["settings.countdown", "settings.workoutView"] {
                let row = app.descendants(matching: .any).matching(identifier: id).firstMatch
                XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5), id)
            }
            #else
            let initial = button(app, "settings.countdown.5")
            XCTAssertTrue(initial.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertTrue(initial.isSelected)
            XCTAssertTrue(button(app, "settings.workoutView.programs").isSelected)
            tap(app, "settings.countdown.10")
            XCTAssertTrue(button(app, "settings.countdown.10").wait(for: \.isSelected, toEqual: true, timeout: 5))
            tap(app, "settings.workoutView.combined")
            XCTAssertTrue(button(app, "settings.workoutView.combined")
                .wait(for: \.isSelected, toEqual: true, timeout: 5))
            let tab = button(app, "tab.account")
            for id in ["settings.countdown.0", "settings.countdown.10",
                       "settings.workoutView.programs", "settings.workoutView.combined"] {
                let target = button(app, id)
                XCTAssertTrue(target.isHittable, id)
                XCTAssertGreaterThanOrEqual(target.frame.minY, app.staticTexts["heading.account"].frame.maxY, id)
                XCTAssertLessThanOrEqual(target.frame.maxY, tab.frame.minY, id)
            }
            #endif
        case "calendar-emoji":
            tap(app, "tab.calendar")
            XCTAssertTrue(app.staticTexts["1 workout this month"].waitForExistence(timeout: 6))
        case "calendar-color":
            tap(app, "tab.account")
            tap(app, "settings.mark.color.blue")
            XCTAssertTrue(button(app, "settings.mark.color.blue").wait(for: \.isSelected, toEqual: true, timeout: 5))
            tap(app, "tab.calendar")
            XCTAssertTrue(app.staticTexts["1 workout this month"].waitForExistence(timeout: 6))
        case "review":
            tap(app, "tab.account")
            tap(app, "workout.files")
            tap(app, "Import from Files")
            XCTAssertTrue(button(app, "Import as inactive").waitForExistence(timeout: 6))
            let tab = app.descendants(matching: .any).matching(identifier: "sheet.tab.0").firstMatch
            reveal(tab, in: app)
        #endif
        default:
            XCTFail("Unknown state \(state)")
        }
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
