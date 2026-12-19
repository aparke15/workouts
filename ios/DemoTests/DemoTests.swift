import XCTest

@MainActor
final class DemoTests: XCTestCase {
    let app = XCUIApplication()

    func launch(_ key: String, light: Bool = false) {
        continueAfterFailure = false
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["DEMO_KEY"] = key
        app.launchEnvironment["DEMO_LIGHT"] = light ? "1" : "0"
        app.launch()
        XCTAssertTrue(app.scrollViews["offline"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["instructions"].exists)
        XCTAssertFalse(app.sliders["demo.position"].exists)
    }

    func play() {
        app.buttons["demo.play"].tap()
        XCTAssertTrue(app.buttons["demo.toggle"].waitForExistence(timeout: 8))
    }

    func capture(_ name: String) {
        let screen = XCUIScreen.main
        var last = screen.screenshot()
        for _ in 0..<12 {
            let image = screen.screenshot()
            if image.pngRepresentation == last.pngRepresentation {
                let shot = XCTAttachment(data: image.pngRepresentation, uniformTypeIdentifier: "public.png")
                shot.name = "demo-" + name
                shot.lifetime = .keepAlways
                add(shot)
                return
            }
            last = image
        }
        XCTFail("No stable image for " + name)
    }

    func testControls() throws {
        launch("bench press")
        play()
        let toggle = app.buttons["demo.toggle"]
        let position = app.sliders["demo.position"]
        XCTAssertEqual(toggle.label, "Pause demo")
        position.adjust(toNormalizedSliderPosition: 0.5)
        XCTAssertEqual(toggle.label, "Resume demo")
        XCTAssertTrue(app.buttons["demo.angle.quarter"].isSelected)
        capture("bench-press")
        try app.performAccessibilityAudit()
        app.buttons["demo.angle.side"].tap()
        XCTAssertTrue(app.buttons["demo.angle.side"].isSelected)
        let figure = app.images["demo.figure"]
        XCTAssertTrue(figure.exists)
        figure.swipeLeft()
        XCTAssertFalse(app.buttons["demo.angle.side"].isSelected)
        app.buttons["Switch theme"].tap()
        let value = position.value as? String
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(toggle.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(position.value as? String, value)
        toggle.tap()
        XCTAssertEqual(toggle.label, "Pause demo")
        app.buttons["Switch exercise"].tap()
        XCTAssertFalse(position.exists)
        play()
        XCTAssertTrue(toggle.wait(for: \.label, toEqual: "Resume demo", timeout: 7))
        toggle.tap()
        XCTAssertEqual(toggle.label, "Pause demo")
    }

    func testAtlas() {
        launch("atlas check")
        XCTAssertTrue(app.staticTexts["Atlas matches"].exists)
    }

    func testDamagedTrackAndRetryKeepInstructionsAvailable() {
        launch("broken test fixture")
        app.buttons["demo.play"].tap()
        XCTAssertTrue(app.buttons["demo.retry"].waitForExistence(timeout: 5))
        app.buttons["demo.retry"].tap()
        XCTAssertTrue(app.buttons["demo.retry"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["instructions"].isHittable)
        app.buttons["Switch exercise"].tap()
        play()
    }

    func testUnsupported() {
        launch("unknown exercise")
        XCTAssertFalse(app.buttons["demo.play"].exists)
        XCTAssertFalse(app.buttons["demo.retry"].exists)
    }

    func testEquipment() throws {
        for (key, angle, light) in [("face pull","side",true), ("stationary bike","quarter",false),
                                    ("dumbbell back squat","front",true), ("rowing machine","quarter",false),
                                    ("lat pulldown","back",false), ("side plank","quarter",true)] {
            launch(key, light: light)
            play()
            app.buttons["demo.toggle"].tap()
            app.sliders["demo.position"].adjust(toNormalizedSliderPosition: key == "side plank" ? 1 : 0.5)
            XCTAssertEqual(app.buttons["demo.toggle"].label, "Resume demo")
            app.buttons["demo.angle." + angle].tap()
            XCTAssertTrue(app.buttons["demo.angle." + angle].isSelected)
            capture(key.replacingOccurrences(of: " ", with: "-"))
            if key == "face pull" { try app.performAccessibilityAudit() }
            app.terminate()
        }
    }
}
