import UIKit
import XCTest

/// Installed in a disposable tree only. Keep this compatible with both revisions.
@MainActor
final class ControlsVisualTests: XCTestCase {
    func testScreenshots() throws { try matrix(auditing: false) }
    func testAccessibility() throws { try matrix(auditing: true) }

    private func matrix(auditing: Bool) throws {
        continueAfterFailure = auditing
        XCUIDevice.shared.orientation = .portrait
        for mode in ["dark", "light"] {
            for size in ["default", "large"] {
                for state in ControlsFixture.State.allCases {
                    let name = "controls-\(state.rawValue)-\(mode)-\(size)"
                    try XCTContext.runActivity(named: name) { activity in
                        let fixture = ControlsFixture()
                        let app = fixture.app
                        defer { app.terminate() }
                        app.launchEnvironment["CONTROLS_MODE"] = mode
                        app.launchEnvironment["CONTROLS_SIZE"] = size
                        fixture.open(state)
                        fixture.populate(state)
                        let log = app.buttons.matching(NSPredicate(format: "label == %@", "Log set")).firstMatch
                        XCTAssertTrue(log.exists || log.waitForExistence(timeout: 5))
                        XCTAssertTrue(log.isEnabled)
                        // Return to the same top edge after keyboard avoidance.
                        app.swipeDown()
                        app.swipeDown()
                        // After keyboard scrolling, XCTest can retain offscreen List
                        // elements with no corresponding view. Exercise foreground
                        // recovery and require exactly the same pixels before auditing.
                        let frame = XCUIScreen.main.screenshot().pngRepresentation
                        XCUIDevice.shared.press(.home)
                        app.activate()
                        let restored = NSPredicate { _, _ in
                            XCUIScreen.main.screenshot().pngRepresentation == frame
                        }
                        let ready = XCTNSPredicateExpectation(predicate: restored, object: nil)
                        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed, name)
                        if state == .typical {
                            XCTAssertEqual(app.textFields["actual.weight"].value as? String, "42.5")
                        }
                        if state != .empty {
                            XCTAssertEqual(app.textFields["actual.reps"].value as? String, state == .long ? "1234.5" : "8")
                        }
                        try record(name, app: app, activity: activity, auditing: auditing)
                        if size == "large" {
                            // Pin the actions to the bottom via the overlay's
                            // scroll reader. No gesture velocity in the reference.
                            app.descendants(matching: .any)["home.title"].tap()
                            XCTAssertTrue(log.wait(for: \.isHittable, toEqual: true, timeout: 5))
                            try record(name + "-actions", app: app, activity: activity, auditing: auditing)
                        }
                    }
                }
            }
        }
    }

    private func record(_ name: String, app: XCUIApplication, activity: XCTActivity, auditing: Bool) throws {
        if auditing {
            try app.performAccessibilityAudit()
            return
        }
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
