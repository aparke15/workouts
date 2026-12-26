import XCTest

/// Excel program import, CSV export and account preferences (#121, item 4).
/// Files go through the UUID-scoped -testBackupFiles directory; nothing
/// leaves the simulator.
@MainActor
final class FilesSettingsTests: XCTestCase {
    private let app = XCUIApplication()
    private let id = UUID().uuidString

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = id
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-testBackupFiles"] + flags
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Scrolls the current screen until the element is on screen.
    @discardableResult
    private func reveal(_ identifier: String, line: UInt = #line) -> XCUIElement {
        let target = element(identifier)
        if !target.settlesOnScreen() {
            for _ in 0..<6 where !(target.exists && target.isHittable) { app.swipeUp() }
        }
        XCTAssertTrue(target.waitForExistence(timeout: 5), identifier, line: line)
        return target
    }

    private func tap(_ title: String, line: UInt = #line) {
        let button = app.buttons[title].firstMatch
        if !(button.exists && button.isHittable) { reveal(title, line: line) }
        XCTAssertTrue(button.waitForExistence(timeout: 6), title, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 3), title, line: line)
        button.tap()
    }

    private func message(_ title: String, _ text: String? = nil, line: UInt = #line) {
        let alert = app.alerts[title]
        XCTAssertTrue(alert.waitForExistence(timeout: 6), title, line: line)
        if let text { XCTAssertTrue(alert.staticTexts[text].exists, text, line: line) }
        alert.buttons["OK"].tap()
    }

    private func selected(_ identifier: String) -> Bool {
        let button = app.buttons[identifier].firstMatch
        return button.waitForExistence(timeout: 5) && button.isSelected
    }

    func testSpreadsheetReviewImportExportAndRelaunch() {
        launch(["-sheetProgramFile"])
        tap("tab.account")
        tap("account.exportSets")
        message("Nothing to export", "Log a set first, then export again.")
        tap("workout.files")
        tap("Import from Files")
        XCTAssertTrue(app.buttons["Import as inactive"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Training block"].exists)
        let lower = reveal("sheet.tab.0")
        XCTAssertTrue(lower.label.contains("Lower (Mon)"), lower.label)
        XCTAssertTrue(lower.label.contains("2 logged, 2 skipped"), lower.label)
        let cardio = reveal("sheet.tab.1")
        XCTAssertTrue(cardio.label.contains("Circuit"), cardio.label)
        XCTAssertTrue(cardio.label.contains("0 logged, 2 skipped"), cardio.label)
        // Cancel saves nothing.
        tap("Cancel")
        XCTAssertTrue(app.staticTexts["No programs yet"].waitForExistence(timeout: 5))
        tap("Import from Files")
        tap("Import as inactive")
        message("Program imported")
        let row = app.buttons["program.export.0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue((row.value as? String)?.contains("Just imported") == true)
        tap("Done")
        tap("account.exportSets")
        message("Sets saved")

        app.terminate()
        launch()
        tap("tab.account")
        tap("workout.files")
        let reopened = app.buttons["program.export.0"]
        XCTAssertTrue(reopened.waitForExistence(timeout: 5))
        XCTAssertTrue(reopened.label.contains("Training block"), reopened.label)
        XCTAssertTrue((reopened.value as? String)?.contains("Inactive") == true)
        XCTAssertFalse(app.buttons["program.export.1"].exists)
    }

    func testDamagedSpreadsheetChangesNothing() {
        launch(["-damagedSheet"])
        tap("tab.account")
        tap("workout.files")
        tap("Import from Files")
        let alert = app.alerts["Couldn’t open program"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts[
            "The spreadsheet is damaged or incomplete. Save it again in Excel and choose the new copy."].exists)
        XCTAssertFalse(alert.buttons["Retry"].exists)
        alert.buttons["OK"].tap()
        XCTAssertTrue(app.staticTexts["No programs yet"].waitForExistence(timeout: 5))
    }

    func testUnitAndMarkRetryAfterStorageFailureAndPersist() {
        launch(["-failFirstPreference"])
        tap("tab.account")
        XCTAssertTrue(app.buttons["workout.files"].isHittable)
        XCTAssertTrue(app.buttons["account.plates"].isHittable)
        reveal("settings.unit.lb")
        XCTAssertFalse(selected("settings.unit.lb"))
        XCTAssertFalse(selected("settings.unit.kg"))
        tap("settings.unit.kg")
        let failure = app.alerts["Couldn’t save setting"]
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertTrue(failure.staticTexts["Storage is full. Free up space and try again."].exists)
        XCTAssertFalse(selected("settings.unit.lb"))
        XCTAssertFalse(selected("settings.unit.kg"))
        failure.buttons["Retry"].tap()
        XCTAssertTrue(app.buttons["settings.unit.kg"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        // A fast swipe can leave only the edge of blue below the header
        // and scroll the accent swatch out of the lazy grid.
        if !app.buttons["settings.mark.color.blue"].settlesOnScreen() { app.swipeUp(velocity: .slow) }
        tap("settings.mark.color.blue")
        XCTAssertTrue(app.buttons["settings.mark.color.blue"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(app.buttons["settings.mark.color.accent"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings.mark.color.accent"].isSelected)

        app.terminate()
        launch()
        tap("tab.account")
        reveal("settings.unit.kg")
        XCTAssertTrue(selected("settings.unit.kg"))
        XCTAssertFalse(app.buttons["settings.unit.lb"].isSelected)
        reveal("settings.mark.color.blue")
        XCTAssertTrue(selected("settings.mark.color.blue"))

        tap("tab.workout")
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        let increment = reveal("exercise.increment")
        XCTAssertEqual(increment.value as? String, "2.5")
        XCTAssertTrue(selected("kg"))
        XCTAssertFalse(app.buttons["lb"].isSelected)
    }

    func testStalePreferenceReloadsBeforeSaving() {
        launch(["-stalePreference"])
        tap("tab.account")
        reveal("settings.unit.kg")
        tap("settings.unit.kg")
        message("Settings changed", "Another change was saved first. Check the current settings and try again.")
        // The competing change is shown, not overwritten.
        XCTAssertTrue(selected("settings.unit.kg"))
        reveal("settings.mark.color.blue")
        XCTAssertTrue(selected("settings.mark.color.blue"))
        tap("settings.unit.lb")
        XCTAssertTrue(app.buttons["settings.unit.lb"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(selected("settings.mark.color.blue"))
    }

    func testOwnEmojiMarkIsValidatedAndKept() {
        launch()
        tap("tab.account")
        let field = reveal("settings.mark.custom")
        let use = app.buttons["settings.mark.use"]
        XCTAssertFalse(use.isEnabled)
        field.tap()
        field.typeText("ok")
        XCTAssertFalse(use.isEnabled)
        field.clearText()
        field.typeText("🧘")
        XCTAssertTrue(use.wait(for: \.isEnabled, toEqual: true, timeout: 3))
        use.tap()
        let custom = reveal("settings.mark.emoji.custom")
        XCTAssertTrue(custom.wait(for: \.isSelected, toEqual: true, timeout: 5))
        tap("settings.mark.emoji.0")
        XCTAssertTrue(app.buttons["settings.mark.emoji.0"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(app.buttons["settings.mark.emoji.custom"].exists)
    }
}

private extension XCUIElement {
    func clearText() {
        guard let text = value as? String, !text.isEmpty else { return }
        tap()
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count))
    }
}
