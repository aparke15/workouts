import XCTest

/// Themes (#123): built-in, system and custom themes, contrast checks,
/// reset, failure, conflict and offline relaunch. Synthetic data only.
@MainActor
final class ThemeJourneyTests: XCTestCase {
    private let app = XCUIApplication()
    private let id = UUID().uuidString

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = id
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    private func reveal(_ control: XCUIElement, line: UInt = #line) {
        if control.exists && control.isHittable { return }
        if control.wait(for: \.isHittable, toEqual: true, timeout: 2) { return }
        for _ in 0..<8 where !control.exists || !control.isHittable { app.swipeUp(velocity: .slow) }
        for _ in 0..<8 where !control.exists || !control.isHittable { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(control.isHittable, control.description, line: line)
    }

    private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func tap(_ id: String, line: UInt = #line) {
        let control = button(id)
        reveal(control, line: line)
        XCTAssertTrue(control.isEnabled || control.wait(for: \.isEnabled, toEqual: true, timeout: 4), id, line: line)
        control.tap()
    }

    private func selected(_ id: String, line: UInt = #line) {
        let control = button(id)
        XCTAssertTrue(control.waitForExistence(timeout: 5), id, line: line)
        XCTAssertTrue(control.wait(for: \.isSelected, toEqual: true, timeout: 5), id, line: line)
    }

    private func current(_ title: String, line: UInt = #line) {
        let card = element("theme.current")
        XCTAssertTrue(card.waitForExistence(timeout: 5), line: line)
        let expected = NSPredicate(format: "label == %@", "Current theme, \(title)")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: expected, evaluatedWith: card)], timeout: 5), .completed,
                       "\(card.label)", line: line)
    }

    private func openThemes(showing title: String) {
        tap("tab.account")
        let entry = button("account.theme")
        reveal(entry)
        XCTAssertEqual(entry.value as? String, title)
        XCTAssertGreaterThanOrEqual(entry.frame.height, 44 - 0.5)
        entry.tap()
        XCTAssertTrue(button("theme.done").waitForExistence(timeout: 5))
        current(title)
    }

    private func replaceHex(_ key: String, with value: String) {
        let field = app.textFields["theme.custom.\(key).hex"].firstMatch
        reveal(field)
        let old = field.value as? String ?? ""
        field.focus(atEnd: true)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + value)
        field.expectText(value)
    }

    private func check(_ prefix: String, line: UInt = #line) {
        let text = app.staticTexts["theme.custom.check"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 4), line: line)
        let expected = NSPredicate(format: "label BEGINSWITH %@", prefix)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: expected, evaluatedWith: text)], timeout: 4), .completed,
                       text.label, line: line)
    }

    func testThemeAndUnitSurviveTogetherAndSeedNewExercise() {
        launch()
        openThemes(showing: "Midnight")
        tap("theme.option.plum")
        current("Plum")
        tap("theme.done")
        tap("settings.unit.lb")
        selected("settings.unit.lb")
        tap("settings.mark.color.blue")
        selected("settings.mark.color.blue")
        app.terminate()
        launch()
        openThemes(showing: "Plum")
        tap("theme.done")
        selected("settings.unit.lb")
        reveal(button("settings.mark.color.blue"))
        selected("settings.mark.color.blue")
        tap("tab.workout")
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        let increment = app.textFields["exercise.increment"]
        reveal(increment)
        XCTAssertEqual(increment.value as? String, "5")
        selected("lb")
        XCTAssertFalse(button("kg").isSelected)
    }

    /// iOS alone would press the button that such a drag starts on (ScrollingEndsPresses.swift).
    func testScrollingOrClosingTheSheetPressesNothing() {
        launch()
        openThemes(showing: "Midnight")
        let system = button("theme.option.system")
        XCTAssertTrue(system.settlesOnScreen())
        system.drag(by: 500, after: 0.35)
        XCTAssertTrue(button("theme.done").waitForNonExistence(timeout: 5), "The drag didn’t close the sheet")
        XCTAssertEqual(button("account.theme").value as? String, "Midnight")

        tap("account.theme")
        let plum = button("theme.option.plum"), navy = button("theme.option.navy")
        for (distance, rest) in [(-20, 0.05), (25, 0.35), (-120, 0.35), (120, 0.05)] as [(CGFloat, TimeInterval)] {
            XCTAssertTrue(plum.settlesOnScreen(), "The next scroll wouldn’t start on the button")
            plum.drag(by: distance, after: rest)
            RunLoop.current.run(until: .now.addingTimeInterval(1))
            XCTAssertFalse(plum.isSelected, "Scrolling by \(distance) points after \(rest) seconds picked a theme")
        }

        // A tap can last, and the finger can slip a little.
        plum.press(forDuration: 0.5)
        selected("theme.option.plum")
        navy.drag(by: 5)
        selected("theme.option.navy")
    }

    func testBuiltInSystemCustomResetAndOfflineRelaunch() {
        launch()
        openThemes(showing: "Midnight")
        selected("theme.option.midnight")
        selected("theme.scheme.dark")
        XCTAssertFalse(button("theme.reset").isEnabled)
        XCTAssertFalse(button("theme.option.custom").exists)

        // A pick applies at once and the sheet stays open.
        tap("theme.option.plum")
        selected("theme.option.plum")
        current("Plum")
        XCTAssertFalse(button("theme.option.midnight").isSelected)
        tap("theme.scheme.light")
        selected("theme.scheme.light")
        tap("theme.option.sand")
        selected("theme.option.sand")
        current("Sand")
        tap("theme.option.system")
        selected("theme.option.system")
        current("System")

        // Unreadable colors are explained and cannot be used.
        tap("theme.custom.edit")
        XCTAssertTrue(app.textFields["theme.custom.base.hex"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["theme.custom.base.hex"].value as? String, "#000000")
        replaceHex("base", with: "#777777")
        replaceHex("ink", with: "#888888")
        tap("Done")
        check("Text is hard to read on that background")
        XCTAssertFalse(button("theme.custom.use").isEnabled)
        replaceHex("accent", with: "12345")
        XCTAssertTrue(app.staticTexts["theme.custom.accent.hex.problem"].waitForExistence(timeout: 3))
        tap("Done")
        XCTAssertEqual(app.textFields["theme.custom.accent.hex"].value as? String, "#a3e635")
        tap("theme.custom.reset")
        check("Readable: text 20.1:1, accent 13.9:1.")

        // Start from a built-in theme, then change the accent.
        tap("theme.custom.start")
        let navy = app.buttons["Navy"].firstMatch
        XCTAssertTrue(navy.waitForExistence(timeout: 4))
        navy.tap()
        XCTAssertEqual(app.textFields["theme.custom.base.hex"].value as? String, "#0b1220")
        replaceHex("accent", with: "#ffaa00")
        tap("Done")
        check("Readable:")
        XCTAssertTrue(element("theme.custom.preview").exists)
        tap("theme.custom.use")
        selected("theme.option.custom")
        current("Custom")

        // The default is Midnight. The custom colors stay available.
        tap("theme.reset")
        selected("theme.option.midnight")
        current("Midnight")
        XCTAssertTrue(button("theme.option.custom").exists)
        // Reset is at the bottom. On a taller phone XCTest can report the
        // custom option as hittable while it sits behind the sheet toolbar.
        app.swipeDown()
        XCTAssertGreaterThanOrEqual(button("theme.option.custom").frame.minY,
                                    app.navigationBars.firstMatch.frame.maxY)
        tap("theme.option.custom")
        selected("theme.option.custom")
        tap("theme.done")
        XCTAssertTrue(button("theme.done").waitForNonExistence(timeout: 5))
        XCTAssertEqual(button("account.theme").value as? String, "Custom")
        XCTAssertTrue(button("account.backups").exists)

        app.terminate()
        launch()
        openThemes(showing: "Custom")
        selected("theme.option.custom")
        tap("theme.custom.edit")
        XCTAssertTrue(app.textFields["theme.custom.base.hex"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["theme.custom.base.hex"].value as? String, "#0b1220")
        XCTAssertEqual(app.textFields["theme.custom.accent.hex"].value as? String, "#ffaa00")
    }

    func testFailedSaveRetriesAndCancelKeepsTheTheme() {
        launch(["-failFirstTheme"])
        openThemes(showing: "Midnight")
        tap("theme.option.plum")
        let alert = app.alerts["Couldn’t save theme"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        selected("theme.option.midnight")
        current("Midnight")
        tap("theme.option.plum")
        selected("theme.option.plum")
        tap("theme.done")
        app.terminate()
        launch(["-failFirstTheme"])
        openThemes(showing: "Plum")
        tap("theme.option.forest")
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Retry"].tap()
        selected("theme.option.forest")
        current("Forest")
    }

    func testConflictingChangeShowsTheLatestTheme() {
        launch(["-staleFirstTheme"])
        openThemes(showing: "Midnight")
        tap("theme.option.forest")
        let alert = app.alerts["Theme changed"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["OK"].tap()
        // The other change (Plum) wins. Nothing of the stale pick was saved.
        selected("theme.option.plum")
        current("Plum")
        tap("theme.option.forest")
        selected("theme.option.forest")
    }

    func testIncompleteColorCannotSaveAndCustomRetryReturnsToChooser() {
        launch(["-failFirstTheme"])
        openThemes(showing: "Midnight")
        tap("theme.custom.edit")
        replaceHex("accent", with: "ffe")
        XCTAssertTrue(app.staticTexts["theme.custom.accent.hex.problem"].waitForExistence(timeout: 4))
        XCTAssertFalse(button("theme.custom.use").isEnabled)
        app.textFields["theme.custom.accent.hex"].typeText("500")
        tap("Done")
        check("Readable:")
        tap("theme.custom.use")
        let alert = app.alerts["Couldn’t save theme"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Retry"].tap()
        selected("theme.option.custom")
        current("Custom")
        tap("theme.custom.edit")
        XCTAssertTrue(app.textFields["theme.custom.accent.hex"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.textFields["theme.custom.accent.hex"].value as? String, "#ffe500")
    }

    func testLargeTextKeepsOneColumnAndTargets() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"])
        openThemes(showing: "Midnight")
        let first = button("theme.option.midnight")
        let second = button("theme.option.graphite")
        reveal(second)
        XCTAssertGreaterThanOrEqual(first.frame.height, 44 - 0.5)
        XCTAssertGreaterThan(second.frame.minY, first.frame.minY)
        XCTAssertEqual(second.frame.minX, first.frame.minX, accuracy: 1)
        for id in ["theme.scheme.dark", "theme.scheme.light", "theme.custom.edit", "theme.reset"] {
            reveal(button(id))
            XCTAssertGreaterThanOrEqual(button(id).frame.height, 44 - 0.5, id)
        }
        tap("theme.custom.edit")
        for key in ["base", "ink", "accent"] {
            let field = app.textFields["theme.custom.\(key).hex"].firstMatch
            reveal(field)
            XCTAssertGreaterThanOrEqual(field.frame.height, 44 - 0.5, key)
        }
        reveal(button("theme.custom.use"))
        XCTAssertGreaterThanOrEqual(button("theme.custom.use").frame.height, 44 - 0.5)
    }
}
