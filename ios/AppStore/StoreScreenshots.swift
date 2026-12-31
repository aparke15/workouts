import XCTest

/// The App Store screenshots. capture.py copies this file into a disposable
/// copy of the source, so it never runs with the other UI tests.
/// The app is unmodified and signed in to the made-up accounts that
/// capture.py wrote for the Debug-only stand-in server. Every view captured
/// here is also in Release builds.
@MainActor
final class StoreScreenshots: XCTestCase {
    private let app = XCUIApplication()
    private let now = Int64(ProcessInfo.processInfo.environment["STORE_NOW"] ?? "") ?? 0

    private func launch(_ account: String, after seconds: Int64 = 0) {
        continueAfterFailure = false
        // iPhone Duo: 0 is closed, on the outer display. 180 is open, on the inner one.
        if let degrees = Double(ProcessInfo.processInfo.environment["STORE_HINGE"] ?? "") {
            XCTAssertNotNil(XCUIDevice.shared.hinge)
            XCUIDevice.shared.hinge?.angle = degrees * .pi / 180
        }
        app.launchEnvironment["WORKOUT_TEST_ID"] = ProcessInfo.processInfo.environment["STORE_\(account.uppercased())"]
        app.launchEnvironment["WORKOUT_TEST_NOW"] = String(now + seconds * 1000)
        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
        app.launchEnvironment["TZ"] = "America/New_York"
        app.launchArguments = ["-checkOfflineLaunch", "-syntheticAccount", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
    }

    private func signIn(_ account: String) {
        launch(account)
        tap("tab.account")
        tap("account.signIn")
        type("\(account)@example.invalid", into: "signIn.email")
        tap("signIn.send")
        XCTAssertTrue(app.staticTexts["signIn.sent"].waitForExistence(timeout: 20))
        type("000000", into: "signIn.code")
        tap("signIn.verify")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 30))
    }

    private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

    private func tap(_ id: String, line: UInt = #line) { tap(button(id), id, line: line) }

    private func tap(_ target: XCUIElement, _ name: String, line: UInt = #line) {
        XCTAssertTrue(target.waitForExistence(timeout: 30), "\(name) is missing\n\(app.debugDescription)", line: line)
        for _ in 0..<8 where !target.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(target.isEnabled || target.wait(for: \.isEnabled, toEqual: true, timeout: 20), name, line: line)
        target.tap()
    }

    private func type(_ text: String, into id: String, line: UInt = #line) {
        let field = app.textFields[id].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20), id, line: line)
        field.tap()
        field.typeText(text)
    }

    private func text(_ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", part)).firstMatch
    }

    /// Scrolls until `target` starts at `top` (a share of the screen's height).
    private func bring(_ target: XCUIElement, to top: CGFloat, line: UInt = #line) {
        XCTAssertTrue(target.waitForExistence(timeout: 20), line: line)
        let screen = app.windows.firstMatch.frame
        for _ in 0..<12 {
            let distance = target.frame.minY - (screen.minY + screen.height * top)
            if abs(distance) < 12 { return }
            let step = max(-0.5, min(0.5, distance / screen.height))
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: step > 0 ? 0.8 : 0.3))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: (step > 0 ? 0.8 : 0.3) - step))
            let before = target.frame.minY
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
            if abs(target.frame.minY - before) < 1 { return } // The end of the page.
        }
    }

    /// Saves what is on screen, without the alpha channel App Store Connect refuses.
    private func capture(_ name: String, line: UInt = #line) {
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10), line: line)
        Thread.sleep(forTimeInterval: 1.5) // Scroll indicators and transitions fade.
        let seen = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n").lowercased()
        for word in ["synthetic", "example.invalid", "act as", "debug", "lorem"] {
            XCTAssertFalse(seen.contains(word), "\(name) shows \(word)", line: line)
        }
        // A Duo has two displays and only the one in use can be captured, so ask for the app's.
        let duo = XCUIDevice.shared.hinge != nil
        let image = (duo ? app.screenshot() : XCUIScreen.main.screenshot()).image
        let found = "\(Int(image.size.width * image.scale))x\(Int(image.size.height * image.scale))"
        XCTAssertEqual(found, ProcessInfo.processInfo.environment["STORE_SIZE"], line: line)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = image.scale
        format.preferredRange = .standard
        let png = UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in image.draw(at: .zero) }
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "store-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testClient() {
        signIn("sam")
        tap("tab.workout")
        XCTAssertTrue(text("strength block").waitForExistence(timeout: 30))
        capture("program")

        tap("tab.progress")
        XCTAssertTrue(app.descendants(matching: .any)["weekly.chart"].waitForExistence(timeout: 20))
        capture("progress")
        bring(app.staticTexts["muscles.heading"], to: 0.17)
        capture("muscles")
        let weight = app.descendants(matching: .any)["body.heading"]
        for _ in 0..<6 where !weight.exists { app.swipeUp(velocity: .slow) }
        bring(weight, to: 0.17)
        capture("weight")
        tap("muscles.history")
        tap("history.exercise.back squat")
        XCTAssertTrue(app.descendants(matching: .any)["history.chart"].waitForExistence(timeout: 20))
        capture("history")
        tap("history.done")

        tap("tab.calendar")
        tap("calendar.2026-12-15")
        capture("calendar")

        tap("tab.workout")
        tap("workout.timers")
        XCTAssertTrue(app.buttons["timers.back"].waitForExistence(timeout: 20))
        capture("timers")
        tap("timers.back")

        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Start upper b'")).firstMatch, "Start upper b")
        XCTAssertTrue(app.buttons["workout.log"].waitForExistence(timeout: 20))
        for _ in 1...4 { tap("workout.log") }
        app.terminate()
        launch("sam", after: 13 * 60 + 20) // The clock is pinned, so time passes only between launches.
        XCTAssertTrue(app.buttons["workout.log"].waitForExistence(timeout: 30))
        capture("logging")

        tap("guide.workout")
        tap("demo.play")
        XCTAssertTrue(app.buttons["demo.toggle"].waitForExistence(timeout: 60))
        bring(app.descendants(matching: .any)["demo.figure"], to: 0.36)
        capture("guide")
        tap("guide.done")
        app.terminate()
    }

    func testTrainer() {
        signIn("avery")
        tap("tab.account")
        tap("account.coaching")
        XCTAssertTrue(app.descendants(matching: .any)["client.space-sam"].waitForExistence(timeout: 30))
        capture("clients")
        app.terminate()
    }
}
