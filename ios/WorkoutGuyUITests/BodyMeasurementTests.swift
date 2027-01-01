import XCTest

@MainActor
final class BodyMeasurementTests: XCTestCase {
    private let fixture = ControlsFixture()
    private var app: XCUIApplication { fixture.app }

    private func open(_ arguments: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
        app.launchEnvironment["TZ"] = "America/New_York"
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + arguments
        progress()
    }

    private func progress() {
        app.launch()
        fixture.tap("tab.progress")
        fixture.tap("muscles.history")
        XCTAssertTrue(app.staticTexts["progress.empty"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    private func reach(_ id: String) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), id)
        for _ in 0..<6 {
            if button.isHittable { break }
            if button.frame.midY < app.frame.midY { app.swipeDown(velocity: .slow) }
            else { app.swipeUp(velocity: .slow) }
        }
        XCTAssertTrue(button.isHittable, id)
        button.tap()
    }

    func testBodyLimitsCancelRetryEditAndRelaunch() {
        open(["-failFirstBody"])
        reach("body.log")
        XCTAssertFalse(app.buttons["body.save"].isEnabled)
        XCTAssertFalse(app.buttons["body.next"].isEnabled)
        fixture.enter("body.weight", "1501")
        app.textFields["body.weight"].expectText("1501")
        XCTAssertFalse(app.buttons["body.save"].isEnabled)
        fixture.tap("body.cancel")
        XCTAssertTrue(app.staticTexts["body.empty"].waitForExistence(timeout: 5))
        reach("body.log")
        fixture.tap("body.unit.kg")
        fixture.enter("body.weight", "72.5")
        fixture.tap("Done") // The keyboard covers the next field on iOS 18.
        fixture.enter("body.percent", "17")
        fixture.tap("body.save")
        fixture.tap("body.retry")
        let row = app.buttons["body.entry.2027-01-15"]
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        XCTAssertTrue(row.label.contains("72.5 kg · 17%"))
        app.terminate()
        app.launchArguments.removeAll { $0 == "-failFirstBody" }
        progress()
        reach("body.entry.2027-01-15")
        XCTAssertEqual(app.textFields["body.weight"].value as? String, "72.5")
        XCTAssertEqual(app.textFields["body.weight"].label, "Weight (kg)")
        fixture.tap("body.previous")
        XCTAssertFalse(app.buttons["body.save"].isEnabled)
        fixture.enter("body.percent", "19")
        fixture.tap("body.save")
        let prior = app.buttons["body.entry.2027-01-14"]
        XCTAssertTrue(prior.waitForExistence(timeout: 5))
        XCTAssertTrue(prior.label.hasSuffix("19%"))
        XCTAssertTrue(row.label.contains("72.5 kg · 17%"))
        reach("body.delete.2027-01-15")
        // Send the tap immediately. The production undo lasts five seconds.
        app.buttons["body.undo"].firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("72.5 kg · 17%"))
        reach("body.delete.2027-01-15")
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        app.terminate()
        progress()
        XCTAssertFalse(row.exists)
        XCTAssertTrue(prior.label.hasSuffix("19%"))
    }

    func testRetryValidatesEditedWeightBeforeReplacingSavedEntry() {
        open()
        reach("body.log")
        fixture.enter("body.weight", "160")
        fixture.tap("Done") // The keyboard covers the next field on iOS 18.
        fixture.enter("body.percent", "17")
        fixture.tap("body.save")
        let id = "body.entry.2027-01-15"
        XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 5))
        app.terminate()
        app.launchArguments.append("-failFirstBody")
        progress()
        reach(id)
        fixture.tap("body.save")
        let retry = app.buttons["body.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        let field = app.textFields["body.weight"]
        let original = field.value as? String ?? ""
        XCTAssertFalse(original.isEmpty)
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count) + ".")
        field.expectText(".")
        XCTAssertFalse(app.buttons["body.save"].isEnabled)
        XCTAssertFalse(retry.isEnabled)
        field.typeText(XCUIKeyboardKey.delete.rawValue + "161")
        fixture.tap("Done")
        fixture.tap("body.retry")
        XCTAssertTrue(app.buttons["body.save"].waitForNonExistence(timeout: 5))
        app.terminate()
        progress()
        XCTAssertTrue(app.buttons[id].label.contains("161 lb · 17%"))
    }

    func testBodyTrendUnitSelectionAndEarlierDay() {
        open()
        for day in [true, false] {
            reach("body.log")
            if day { fixture.tap("body.previous") }
            fixture.enter("body.weight", day ? "160" : "164")
            fixture.tap("body.save")
            XCTAssertTrue(app.buttons["body.save"].waitForNonExistence(timeout: 5))
        }
        let readout = app.staticTexts["body.readout"]
        XCTAssertTrue(readout.waitForExistence(timeout: 6))
        XCTAssertTrue(readout.label.contains("162 lb average"))
        reach("body.earlier")
        XCTAssertTrue(readout.label.contains("160 lb average"))
        reach("body.unit.kg")
        XCTAssertTrue(readout.label.contains("72.6 kg average"))
        reach("body.later")
        XCTAssertTrue(readout.label.contains("73.5 kg average"))
        XCTAssertTrue(app.buttons["body.entry.2027-01-15"].label.contains("164 lb"))
    }
}
