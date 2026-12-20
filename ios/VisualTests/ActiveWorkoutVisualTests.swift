
extension ControlsVisualTests {
    private func waitForStableFrame() throws {
        let screen = XCUIScreen.main
        var previous = screen.screenshot().pngRepresentation
        let stable = NSPredicate { _, _ in
            let current = XCUIScreen.main.screenshot().pngRepresentation
            defer { previous = current }
            return current == previous
        }
        let ready = XCTNSPredicateExpectation(predicate: stable, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed)
    }

    func testStrengthScreenshots() throws { try strength(auditing: false) }
    func testStrengthAccessibility() throws { try strength(auditing: true) }

    private func strength(auditing: Bool) throws {
        continueAfterFailure = auditing
        XCUIDevice.shared.orientation = .portrait
        for mode in ["dark", "light"] {
            for size in ["default", "large"] {
                for state in ["strength", "swap"] {
                    let name = "controls-\(state)-\(mode)-\(size)"
                    try XCTContext.runActivity(named: name) { activity in
                        let fixture = ControlsFixture()
                        let app = fixture.app
                        defer { app.terminate() }
                        app.launchEnvironment["CONTROLS_MODE"] = mode
                        app.launchEnvironment["CONTROLS_SIZE"] = size
                        fixture.open(.empty, exercise: "strength-a")
                        XCTAssertTrue(app.staticTexts["0 of 19 sets logged"].exists)
                        XCTAssertTrue(app.staticTexts["dumbbell back squat"].exists)
                        XCTAssertTrue(app.buttons["workout.swap"].exists)
                        if state == "swap" {
                            fixture.tap("workout.swap")
                            XCTAssertTrue(app.textFields["Replacement name"].waitForExistence(timeout: 5))
                        }
                        // Settle the system home indicator first, then verify that the
                        // same foreground scene survives a second activation.
                        XCUIDevice.shared.press(.home)
                        app.activate()
                        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
                        try waitForStableFrame()
                        let frame = XCUIScreen.main.screenshot().pngRepresentation
                        XCUIDevice.shared.press(.home)
                        app.activate()
                        let restored = NSPredicate { _, _ in
                            XCUIScreen.main.screenshot().pngRepresentation == frame
                        }
                        let ready = XCTNSPredicateExpectation(predicate: restored, object: nil)
                        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed, name)
                        try record(name, app: app, activity: activity, auditing: auditing)
                    }
                }
            }
        }
    }
}
