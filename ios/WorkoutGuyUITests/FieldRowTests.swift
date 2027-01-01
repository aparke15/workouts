import XCTest

/// A tap on a field's label, or beside its text, starts editing, as a click
/// on a label does on the web. One check for each kind of row.
@MainActor
final class FieldRowTests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        app.launch()
    }

    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), id, line: line)
        button.tap()
    }

    private func closeKeyboard(line: UInt = #line) {
        tap("Done", line: line)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4), line: line)
    }

    private func edit(_ field: XCUIElement, byTapping spot: XCUICoordinate, line: UInt = #line) {
        XCTAssertFalse(app.keyboards.firstMatch.exists, line: line)
        spot.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4), "The tap didn’t start editing", line: line)
    }

    private func label(_ text: String) -> XCUICoordinate {
        app.staticTexts[text].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    /// A point above the middle of the field's text. On iOS 18 the field's
    /// frame is its whole row, and a label can be in it. Later it's the text.
    private func above(_ field: XCUIElement, by distance: CGFloat) -> XCUICoordinate {
        let frame = field.frame, middle = frame.height > 66 ? frame.maxY - 33 : frame.midY
        return app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.minX + 40, dy: middle - distance))
    }

    func testTapsBesideTheTextInAFormStartEditing() {
        launch()
        tap("workout.logWeight")
        let weight = app.textFields["body.weight"]
        XCTAssertTrue(weight.waitForExistence(timeout: 6))
        edit(weight, byTapping: above(weight, by: 40))  // Its label, which isn't an element of its own.
        weight.typeText("181")
        weight.expectText("181")
        closeKeyboard()
        tap("body.cancel")

        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        let name = app.textFields["Exercise name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        edit(name, byTapping: above(name, by: 16))  // The edge of the row.
        let start = app.textFields["Starting weight"].firstMatch
        XCTAssertLessThanOrEqual(name.frame.maxY, start.frame.minY + 1, "VoiceOver’s frames of two rows overlap")
        name.typeText("Press")
        name.expectText("Press")
        closeKeyboard()
        edit(start, byTapping: label("Starting weight"))
        start.typeText("45")
        start.expectText("45")
        closeKeyboard()
    }

    /// The lines of an interval block share a row with its buttons.
    func testFieldsAndButtonsOfABlockKeepTheirOwnTaps() {
        launch()
        tap("workout.timers")
        tap("timers.Build a HIIT timer")
        let name = app.textFields["Block 1 name"], time = app.textFields["Block 1 time"]
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        edit(name, byTapping: above(name, by: 14))
        name.typeText("Burpees")
        name.expectText("Burpees")
        closeKeyboard()
        edit(time, byTapping: label("Time"))
        let old = time.value as? String ?? ""
        time.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + "45")
        time.expectText("45")
        closeKeyboard()
        tap("Move Block 1 down")
        app.textFields["Block 2 name"].expectText("Burpees")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "A button in the row started editing")
    }

    func testTapOnALabelStartsEditingWhileSigningIn() {
        launch(["-syntheticAccount"])
        tap("tab.account")
        tap("account.signIn")
        let email = app.textFields["signIn.email"]
        XCTAssertTrue(email.waitForExistence(timeout: 6))
        edit(email, byTapping: label("Email"))
        email.typeText("coach@example.invalid")
        email.expectText("coach@example.invalid")
        tap("signIn.usePassword")
        let password = app.secureTextFields["signIn.password"]
        XCTAssertTrue(password.waitForExistence(timeout: 4))
        label("Password").tap()
        // Fails unless this field has the keyboard.
        password.typeText("synthetic")
        XCTAssertTrue(app.buttons["signIn.withPassword"].wait(for: \.isEnabled, toEqual: true, timeout: 4))
    }
}
