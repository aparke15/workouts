import XCTest

@MainActor
final class BodyVisualTests: XCTestCase {
    func testScreenshots() throws { try matrix(audit: false) }
    func testAccessibility() throws { try matrix(audit: true) }

    private func matrix(audit: Bool) throws {
        continueAfterFailure = audit
        XCUIDevice.shared.orientation = .portrait
        for state in ["populated", "empty"] {
            let fixture = ControlsFixture()
            let app = fixture.app
            app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
            app.launchEnvironment["TZ"] = "America/New_York"
            app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
            for mode in ["dark", "light"] {
                for size in ["default", "large"] {
                    let name = "body-\(state)-\(mode)-\(size)"
                    try XCTContext.runActivity(named: name) { activity in
                        defer { app.terminate() }
                        app.launchEnvironment["NAVIGATION_MODE"] = mode
                        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
                        app.launchEnvironment["BODY_HISTORY"] = state
                        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                            "-UIPreferredContentSizeCategoryName", size == "large" ? "UICTContentSizeCategoryAccessibilityM" : "UICTContentSizeCategoryL"]
                        app.launch()
                        XCTAssertTrue(app.buttons["home.backups"].waitForExistence(timeout: 8))
                        XCTAssertEqual(app.staticTexts["home.title"].value as? String, "Network guard active")
                        fixture.tap("tab.progress")
                        #if BODY_SECTION
                        let log = app.buttons["body.log"]
                        XCTAssertTrue(log.wait(for: \.isHittable, toEqual: true, timeout: 6))
                        if state == "populated" {
                            let value = app.staticTexts["body.readout"]
                            XCTAssertTrue(value.wait(for: \.isHittable, toEqual: true, timeout: 5))
                            XCTAssertTrue(value.label.contains("168.2 lb average"))
                            XCTAssertLessThanOrEqual(value.frame.maxY, app.buttons["tab.progress"].frame.minY)
                            XCTAssertGreaterThanOrEqual(log.frame.minY, app.staticTexts["heading.progress"].frame.maxY)
                        } else {
                            XCTAssertTrue(app.staticTexts["body.empty"].exists)
                        }
                        #else
                        XCTAssertTrue(app.staticTexts["progress.empty"].wait(for: \.isHittable, toEqual: true, timeout: 6))
                        #endif
                        if audit {
                            let top = app.staticTexts["heading.progress"].frame
                            let bottom = app.buttons["tab.progress"].frame
                            for element in [app.staticTexts["body.heading"], app.buttons["body.log"]] {
                                let frame = element.frame
                                XCTAssertTrue(element.isHittable)
                                XCTAssertGreaterThanOrEqual(frame.minY, top.maxY)
                                XCTAssertLessThanOrEqual(frame.maxY, bottom.minY)
                                XCTAssertTrue(app.frame.contains(frame))
                                print("\(name) \(element.identifier) \(frame) between \(top.maxY) and \(bottom.minY)")
                            }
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
