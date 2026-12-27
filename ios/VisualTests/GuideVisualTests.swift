import UIKit
import XCTest

/// Installed only in isolated visual exports. The earlier build has inline
/// cues in the editor, so compare that reachable state with the new sheet.
@MainActor
final class GuideVisualTests: XCTestCase {
    func testScreenshots() throws { try matrix(audit: false) }
    func testAccessibility() throws { try matrix(audit: true) }

    private func matrix(audit: Bool) throws {
        continueAfterFailure = audit
        XCUIDevice.shared.orientation = .portrait
        for state in ["typical", "long"] {
            let name = state == "typical" ? "goblet squat" : "single-arm plate-loaded lateral raise"
            for mode in ["dark", "light"] {
                for size in ["default", "large"] {
                    let prefix = "guide-\(state)-\(mode)-\(size)"
                    try XCTContext.runActivity(named: prefix) { activity in
                        let fixture = ControlsFixture()
                        let app = fixture.app
                        defer { app.terminate() }
                        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
                        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
                        app.launchEnvironment["TZ"] = "America/New_York"
                        app.launchEnvironment["GUIDE_MODE"] = mode
                        // A row cut to a sliver by the header fails the contrast
                        // audit. Audit the end from the first row that fits whole.
                        if audit { app.launchEnvironment["GUIDE_AUDIT_TOP"] = size == "large" ? "cues" : "steps" }
                        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
                        if size == "large" {
                            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
                        }
                        app.launch()
                        XCTAssertTrue(app.staticTexts["home.title"].waitForExistence(timeout: 10))
                        XCTAssertEqual(app.staticTexts["home.title"].value as? String, "Network guard active")
                        fixture.tap("workout.oneOff")
                        fixture.tap("Start blank workout")
                        fixture.tap("Add exercise for today")
                        fixture.enter("Exercise name", name)
                        fixture.tap("Done")
                        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
                        #if GUIDE_BASELINE
                        fixture.tap("Coaching cues")
                        #else
                        fixture.tap("guide.library")
                        XCTAssertTrue(app.staticTexts["guide.name"].waitForExistence(timeout: 5))
                        XCTAssertEqual(app.staticTexts["guide.name"].label, name)
                        #endif
                        try record(prefix + "-top", app, activity, audit)
                        #if GUIDE_BASELINE
                        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.82))
                        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.25))
                        for _ in 0..<8 {
                            let old = XCUIScreen.main.screenshot().pngRepresentation
                            start.press(forDuration: 0.05, thenDragTo: end)
                            if old == XCUIScreen.main.screenshot().pngRepresentation { break }
                        }
                        #else
                        // The overlay pins the last row through Dynamic Type changes.
                        app.staticTexts["guide.name"].tap()
                        #endif
                        // Let sheet material and scroll indicators settle after dragging.
                        // Two back-to-back screenshots can match mid-transition.
                        Thread.sleep(forTimeInterval: 1.5)
                        #if GUIDE_BASELINE
                        XCTAssertTrue(app.buttons["Save exercise"].isHittable)
                        #else
                        XCTAssertTrue(app.staticTexts["guide.notice"].isHittable)
                        if audit {
                            let list = app.collectionViews.containing(.staticText, identifier: "guide.notice").firstMatch
                            let top = list.frame.minY
                            let rows = list.cells.allElementsBoundByIndex.map(\.frame)
                            XCTAssertTrue(rows.contains { abs($0.minY - top) < 0.5 })
                            XCTAssertFalse(rows.contains { $0.minY < top - 0.5 && $0.maxY > top + 0.5 })
                        }
                        #endif
                        try record(prefix + "-end", app, activity, audit)
                    }
                }
            }
        }
    }

    private func record(_ name: String, _ app: XCUIApplication, _ activity: XCTActivity, _ audit: Bool) throws {
        if audit {
            try app.performAccessibilityAudit()
            return
        }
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
