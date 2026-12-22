import XCTest

@MainActor
final class DemoTests: XCTestCase {
    let app = XCUIApplication()

    func launch(_ key: String, light: Bool = false, large: Bool = false) {
        continueAfterFailure = false
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if large {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
        }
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
        var stable = 0
        for _ in 0..<12 {
            let image = screen.screenshot()
            stable = image.pngRepresentation == last.pngRepresentation ? stable + 1 : 0
            if stable >= 2 {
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

    func testBackgroundDuringPlayback() {
        app.launchEnvironment["DEMO_HOLD"] = "1"
        launch("bench press")
        play()
        let toggle = app.buttons["demo.toggle"]
        let position = app.sliders["demo.position"]
        func expectMotion() {
            XCTAssertEqual(toggle.label, "Pause demo")
            guard let value = position.value as? String else { return XCTFail("Missing demo position") }
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", value), object: position)
            wait(for: [moved], timeout: 5)
        }
        expectMotion()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        let resume = app.buttons["Return to active phase"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.label, "Pause demo")
        let frozen = position.value as? String
        XCTAssertNotNil(frozen)
        for _ in 0..<4 {
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertEqual(position.value as? String, frozen)
        }
        resume.tap()
        expectMotion()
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

    func testLargeTextAngles() throws {
        launch("bicep curl", large: true)
        play()
        let pause = app.buttons["demo.toggle"]
        pause.tap()
        XCTAssertEqual(pause.label, "Resume demo")
        let back = app.buttons["demo.angle.back"]
        if !back.isHittable { app.swipeUp() }
        XCTAssertTrue(back.isHittable)
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
        back.tap()
        XCTAssertTrue(back.isSelected)
        try app.performAccessibilityAudit()
    }

    func testMovingEquipmentAndPause() {
        launch("rowing machine")
        play()
        let figure = app.images["demo.figure"]
        let toggle = app.buttons["demo.toggle"]
        let first = figure.screenshot().pngRepresentation
        var changed = false
        for _ in 0..<10 {
            if figure.screenshot().pngRepresentation != first {
                changed = true
                break
            }
        }
        XCTAssertTrue(changed)
        toggle.tap()
        let slider = app.sliders["demo.position"]
        slider.adjust(toNormalizedSliderPosition: 0)
        capture("rowing-start")
        let start = figure.screenshot().pngRepresentation
        slider.adjust(toNormalizedSliderPosition: 0.5)
        capture("rowing-middle")
        XCTAssertNotEqual(figure.screenshot().pngRepresentation, start)
        XCTAssertEqual(toggle.label, "Resume demo")
    }

    // Each covers something the first 64 demos did not: drawn stations, bent
    // ropes and bands, open hands, one-sided highlights or turning handles.
    static let fixtures = [("bench press","quarter",false), ("machine chest press","side",true),
                           ("smith machine bench press","quarter",false), ("ring muscle-up","front",false),
                           ("rope climb","quarter",true), ("battle ropes","quarter",false),
                           ("banded push-up","quarter",true), ("balance dome squat","front",false),
                           ("ball pike","side",true), ("handstand hold","side",false),
                           ("bulgarian split squat","side",false), ("suitcase carry","front",true),
                           ("dumbbell snatch","quarter",false), ("kettlebell tibialis raise","quarter",true)]

    func testEquipment() throws {
        for (key, angle, light) in [("face pull","side",true), ("stationary bike","quarter",false),
                                    ("dumbbell back squat","front",true), ("elliptical","side",true),
                                    ("lat pulldown","back",false), ("side plank","quarter",true)]
                                    + Self.fixtures {
            launch(key, light: light)
            play()
            app.buttons["demo.toggle"].tap()
            app.sliders["demo.position"].adjust(toNormalizedSliderPosition: ["side plank", "handstand hold"].contains(key) ? 1 : 0.5)
            XCTAssertEqual(app.buttons["demo.toggle"].label, "Resume demo")
            app.buttons["demo.angle." + angle].tap()
            XCTAssertTrue(app.buttons["demo.angle." + angle].isSelected)
            capture(key.replacingOccurrences(of: " ", with: "-"))
            if key == "face pull" { try app.performAccessibilityAudit() }
            app.terminate()
        }
    }
}
