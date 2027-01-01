import XCTest

/// Backups, program files, sheets and CSV while signed in (#119), against the
/// Debug-only synthetic server and the test's own files. both@ has their own
/// programs, a trainer and a client.
@MainActor
final class SignedInFilesTests: XCTestCase {
    private let app = XCUIApplication()

    private func open(_ email: String, _ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-checkOfflineLaunch", "-syntheticAccount", "-testBackupFiles", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US"] + flags
        app.launch()
        tap("tab.account")
        tap("account.signIn")
        type(email, into: "signIn.email")
        tap("signIn.send")
        XCTAssertTrue(app.staticTexts["signIn.sent"].waitForExistence(timeout: 6))
        type("000000", into: "signIn.code")
        tap("signIn.verify")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["account.switchSpace"].waitForExistence(timeout: 12))
    }

    private func type(_ text: String, into id: String, line: UInt = #line) {
        let field = app.textFields[id].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6), id, line: line)
        field.tap()
        field.typeText(text)
    }

    private func tap(_ title: String, line: UInt = #line) {
        let button = app.buttons[title].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), title, line: line)
        for _ in 0..<6 where !button.settlesOnScreen() { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 6), title, line: line)
        app.letAlertOpen()
        button.tap()
    }

    private func message(_ title: String, line: UInt = #line) {
        let alert = app.alerts[title]
        XCTAssertTrue(alert.waitForExistence(timeout: 10), title, line: line)
        alert.buttons["OK"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5), line: line)
    }

    private func screenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testBackupCoversTheAccount() {
        open("both@example.invalid")
        tap("account.backups")
        XCTAssertTrue(app.buttons["Restore from Files"].waitForExistence(timeout: 6))
        screenshot("signed-in-backups")
        tap("Export to Files")
        message("Backup saved")
    }

    /// A file from a phone that was never signed in goes into the account's
    /// own programs, and up to the server.
    func testRestoreGoesIntoTheAccount() {
        open("a@example.invalid")
        tap("account.backups")
        tap("Restore from Files")
        XCTAssertTrue(app.staticTexts["Source, Personal phone backup"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Destination, My programs"].exists)
        tap("Include account records")
        let restore = app.buttons["Restore records"], owner = app.switches["backup.owner"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 6))
        for _ in 0..<6 where !owner.exists || !owner.isHittable || owner.frame.maxY > restore.frame.minY - 16 {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertFalse(restore.isEnabled)
        owner.switches.firstMatch.tap()
        screenshot("signed-in-restore-confirm")
        tap("Restore records")
        let alert = app.alerts["Restore to your account?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        alert.buttons["Restore"].tap()
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["backup.restored"].label, "Restored 3 records")
        tap("Done")

        tap("tab.account")
        tap("account.syncNow")
        let status = app.descendants(matching: .any)["account.syncStatus"].firstMatch
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Sync: synced", timeout: 12), status.label)
        XCTAssertFalse(app.staticTexts["account.refused"].exists)
        tap("workout.files")
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'program.export.' AND label CONTAINS 'Restored strength'"))
        XCTAssertTrue(row.firstMatch.waitForExistence(timeout: 6))
    }

    func testNoConnectionOffersWhatThisIPhoneHas() {
        open("both@example.invalid", ["-syntheticBackupOffline"])
        tap("account.backups")
        tap("Export to Files")
        let alert = app.alerts["No connection"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Training with pat@example.invalid"))
            .firstMatch.exists)
        screenshot("signed-in-backup-offline")
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(app.alerts["Backup saved"].waitForExistence(timeout: 2))
        tap("Export to Files")
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["Save this iPhone only"].tap()
        message("Backup saved")
    }

    /// Over a file with three spaces.
    func testRestoreOffersOnlyTheShownSpacesSection() {
        open("both@example.invalid", ["-readTestExport"])
        tap("account.backups")
        tap("Export to Files")
        message("Backup saved")
        tap("Restore from Files")
        // Own programs, the client Lee, then Pat's space, which is on screen.
        let shown = app.buttons["backup.section.2"]
        XCTAssertTrue(shown.waitForExistence(timeout: 8))
        XCTAssertTrue(shown.isSelected)
        XCTAssertFalse(app.buttons["backup.section.0"].isEnabled)
        XCTAssertFalse(app.buttons["backup.section.1"].isEnabled)
        XCTAssertTrue(app.staticTexts["Source, Account backup"].exists)
        screenshot("signed-in-restore-review")
        XCTAssertFalse(app.buttons["Nothing to restore"].isEnabled, "everything in the file is already here")
    }

    func testAClientExportsButCannotImport() {
        open("client@example.invalid", ["-sheetProgramFile"])
        tap("workout.files")
        XCTAssertTrue(app.staticTexts["program.trainerOnly"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Import from Files"].exists)
        screenshot("signed-in-client-programs")
        tap("program.export.0")
        message("Program saved")
        tap("Done")
        tap("account.exportSets")
        message("Nothing to export")
    }

    func testATrainerImportsASheetIntoTheClientsSpace() {
        open("coach@example.invalid", ["-sheetProgramFile"])
        tap("account.switchSpace")
        tap("spaces.row.space-coach")
        tap("tab.account")
        tap("workout.files")
        tap("Import from Files")
        XCTAssertTrue(app.staticTexts["Destination, Casey (client)"].waitForExistence(timeout: 6))
        tap("Import as inactive")
        message("Program imported")
        XCTAssertTrue(app.buttons["Export Training block"].waitForExistence(timeout: 6)
            || app.buttons["program.export.0"].label.contains("Training block"))
        tap("Done")
        // Not in the trainer's own programs.
        tap("account.switchSpace")
        tap("spaces.row.space-own")
        tap("tab.account")
        tap("workout.files")
        XCTAssertTrue(app.buttons["program.export.0"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["program.export.1"].exists)
    }
}
