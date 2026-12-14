import XCTest

@MainActor
final class BackupTests: XCTestCase {
    private let app = XCUIApplication()
    private let id = UUID().uuidString

    private func launch(_ flags: [String] = [], substituteFiles: Bool = true) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = id
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            + (substituteFiles ? ["-testBackupFiles"] : []) + flags
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    private func tap(_ title: String, line: UInt = #line) {
        let button = app.buttons[title].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 6), title, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 3), title, line: line)
        button.tap()
    }

    private func message(_ title: String, line: UInt = #line) {
        XCTAssertTrue(app.alerts[title].waitForExistence(timeout: 6), title, line: line)
        app.alerts[title].buttons["OK"].tap()
    }

    private func openFile() {
        tap("home.backups")
        tap("Restore from Files")
    }

    private func ownerSwitch() -> XCUIElement {
        let owner = app.switches["backup.owner"].firstMatch
        // A partially obscured Form row can be hittable below the fixed footer.
        if !owner.exists || !owner.isHittable || owner.frame.maxY > app.buttons["Restore records"].frame.minY - 16 {
            app.swipeUp()
        }
        XCTAssertTrue(owner.waitForExistence(timeout: 5))
        return owner
    }

    private func confirm(cancel: Bool = false) {
        let owner = ownerSwitch()
        XCTAssertFalse(app.buttons["Restore records"].isEnabled)
        owner.switches.firstMatch.tap()
        tap("Restore records")
        let alert = app.alerts["Restore to this iPhone?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons[cancel ? "Cancel" : "Restore"].tap()
    }

    func testReviewCancelRecheckRetryRestoreAndReopen() {
        launch(["-staleFirstRestore", "-failFirstRestore"])
        openFile()
        XCTAssertTrue(app.staticTexts["Source, Personal phone backup"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Choose account records"].isEnabled)
        tap("Include account records")
        tap("Cancel")
        tap("Done")
        XCTAssertTrue(app.textFields["Program name"].waitForExistence(timeout: 4))
        openFile()
        tap("Skip account records")
        XCTAssertTrue(app.staticTexts["Account records excluded"].waitForExistence(timeout: 4))
        tap("Include account records")
        _ = ownerSwitch()
        let skipped = app.staticTexts["backup.skipped"].firstMatch
        XCTAssertTrue(skipped.label.contains("1 damaged"))
        XCTAssertTrue(skipped.label.contains("1 this version"))
        XCTAssertEqual(app.staticTexts["backup.account"].label, "adds 1")
        confirm()
        message("Preview updated")
        confirm()
        let failure = app.alerts["Couldn’t restore backup"]
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertTrue(failure.staticTexts["Storage is full. Free up space and try again."].exists)
        failure.buttons["Retry"].tap()
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["backup.restored"].label, "Restored 3 records")
        tap("Done")
        XCTAssertTrue(app.staticTexts["Restored strength"].waitForExistence(timeout: 4))
        tap("home.backups")
        tap("Export to Files")
        message("Backup saved")
        app.terminate()

        launch(["-readTestExport"])
        XCTAssertTrue(app.staticTexts["Restored strength"].waitForExistence(timeout: 4))
        openFile()
        tap("Include account records")
        XCTAssertTrue(app.buttons["Nothing to restore"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Nothing to restore"].isEnabled)
        XCTAssertEqual(app.staticTexts["backup.space"].label, "2 the same")
        XCTAssertEqual(app.staticTexts["backup.account"].label, "2 the same")
        tap("Cancel")
        tap("Done")
        tap("Start one-off workout")
        tap("Start blank workout")
        XCTAssertTrue(app.buttons["Add exercise for today"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["home.backups"].exists)
    }

    func testCancelFinalConfirmationThenRestoreWithoutAccount() {
        launch()
        openFile()
        tap("Skip account records")
        confirm(cancel: true)
        tap("Cancel")
        tap("Done")
        XCTAssertTrue(app.textFields["Program name"].waitForExistence(timeout: 4))
        openFile()
        tap("Skip account records")
        confirm()
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["backup.restored"].label, "Restored 2 records")
        tap("Done")
        openFile()
        tap("Include account records")
        _ = ownerSwitch()
        XCTAssertEqual(app.staticTexts["backup.space"].label, "2 the same")
        XCTAssertEqual(app.staticTexts["backup.account"].label, "adds 1")
    }

    private func reviewAfterClockRewind(recoverClock: Bool) {
        launch(["-rewindFirstRestore"] + (recoverClock ? ["-staleFirstRestore"] : []))
        openFile()
        tap("Include account records")
        confirm()
        message("Preview updated")
        XCTAssertFalse(app.buttons["Include account records"].exists)
        XCTAssertTrue(app.staticTexts["Account records excluded"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["backup.space"].label, "adds 1 · 1 the same")
        XCTAssertTrue(app.staticTexts["backup.skipped"].firstMatch.label.contains("1 dated in the future"))
        confirm() // requires a fresh owner acknowledgement
    }

    func testRewindCanStillRestoreSpaceWithoutFutureAccount() {
        reviewAfterClockRewind(recoverClock: false)
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["backup.restored"].label, "Restored 1 record")
        tap("Done")
        XCTAssertTrue(app.staticTexts["Restored strength"].waitForExistence(timeout: 4))
    }

    func testAccountChoiceSurvivesTemporaryClockRewind() {
        reviewAfterClockRewind(recoverClock: true)
        message("Preview updated")
        XCTAssertTrue(app.buttons["Include account records"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Include account records"].isSelected)
        _ = ownerSwitch()
        XCTAssertEqual(app.staticTexts["backup.account"].label, "adds 1")
        confirm()
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["backup.restored"].label, "Restored 2 records")
    }

    func testIncompatibleGeneratedPlanOffersAnotherFileWithoutRetry() {
        checkPermanentFailure("-incompatibleBackup", contains: "incompatible")
    }

    func testOversizedGeneratedPlanOffersAnotherFileWithoutRetry() {
        checkPermanentFailure("-oversizedPlan", contains: "size limit")
    }

    private func checkPermanentFailure(_ flag: String, contains message: String) {
        launch([flag])
        openFile()
        confirm()
        let alert = app.alerts["Couldn’t restore backup"]
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        XCTAssertFalse(alert.buttons["Retry"].exists)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", message)).firstMatch.exists)
        alert.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["Restore from Files"].waitForExistence(timeout: 4))
        tap("Done")
        XCTAssertTrue(app.textFields["Program name"].waitForExistence(timeout: 4))
    }

    func testDamagedFileLeavesOriginalUsable() {
        launch(["-damagedBackup"])
        openFile()
        message("Couldn’t open backup")
        tap("Done")
        XCTAssertTrue(app.textFields["Program name"].waitForExistence(timeout: 4))
    }

    func testFilesPickerCancellation() {
        launch(substituteFiles: false)
        tap("home.backups")
        for action in ["Export to Files", "Restore from Files"] {
            tap(action)
            let bar = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].firstMatch
            XCTAssertTrue(bar.waitForExistence(timeout: 10))
            if app.buttons["Cancel"].firstMatch.exists && app.buttons["Cancel"].firstMatch.isHittable {
                app.buttons["Cancel"].firstMatch.tap()
            } else {
                bar.swipeDown(velocity: .fast)
            }
            XCTAssertTrue(app.buttons[action].wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertFalse(app.alerts.firstMatch.exists)
        }
        tap("Done")
        XCTAssertTrue(app.textFields["Program name"].waitForExistence(timeout: 4))
    }
}

extension BackupTests {
    private func createAndShowPrograms() {
        let field = app.textFields["Program name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Strength")
        tap("Create program")
        XCTAssertTrue(app.staticTexts["Strength"].waitForExistence(timeout: 5))
        tap("home.backups")
        tap("backup.programFiles")
    }

    func testProgramFileExportCancelStaleRetryRepeatAndReopen() {
        launch(["-staleFirstImport", "-failFirstImport"])
        createAndShowPrograms()
        tap("program.export.0")
        message("Program saved")
        tap("Import from Files")
        XCTAssertTrue(app.buttons["Import as inactive"].waitForExistence(timeout: 5))
        tap("Cancel")
        XCTAssertFalse(app.buttons["program.export.1"].exists)
        tap("Import from Files")
        tap("Import as inactive")
        message("Couldn’t import program")
        tap("Reload programs")
        tap("Import from Files")
        tap("Import as inactive")
        let failure = app.alerts["Couldn’t import program"]
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertTrue(failure.staticTexts["Storage is full. Free up space and try again."].exists)
        failure.buttons["Retry"].tap()
        message("Program imported")
        XCTAssertTrue((app.buttons["program.export.0"].value as? String)?.contains("Just imported") == true)
        tap("Import from Files")
        tap("Import as inactive")
        message("Program imported")
        tap("Done")
        tap("Done")
        XCTAssertTrue(app.staticTexts["Strength"].waitForExistence(timeout: 5))
        app.terminate()
        launch()
        tap("Program files")
        for i in 0...2 {
            let row = app.buttons["program.export.\(i)"]
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertTrue((row.value as? String)?.contains(i < 2 ? "Inactive" : "Active") == true)
        }
        XCTAssertFalse(app.buttons["program.export.3"].exists)
        tap("program.export.1")
        message("Program saved")
        tap("Import from Files")
        XCTAssertTrue(app.staticTexts["Strength"].waitForExistence(timeout: 5))
        tap("Cancel")
    }

    func testProgramFileRejectsFullBackup() {
        launch(["-useBackupAsProgram"])
        tap("Program files")
        tap("Import from Files")
        let alert = app.alerts["Couldn’t open program"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["This is a full backup. Go back to Backups and choose Restore from Files."].exists)
        XCTAssertFalse(alert.buttons["Retry"].exists)
        alert.buttons["OK"].tap()
        XCTAssertTrue(app.staticTexts["No programs yet"].waitForExistence(timeout: 5))
    }

    func testProgramFilePickerCancellation() {
        launch(substituteFiles: false)
        createAndShowPrograms()
        for action in ["program.export.0", "Import from Files"] {
            tap(action)
            let bar = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].firstMatch
            XCTAssertTrue(bar.waitForExistence(timeout: 10))
            let cancel = app.buttons["Cancel"].firstMatch
            if cancel.exists && cancel.isHittable { cancel.tap() }
            else { bar.swipeDown(velocity: .fast) }
            XCTAssertTrue(app.buttons[action].wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertFalse(app.alerts.firstMatch.exists)
        }
    }
}
