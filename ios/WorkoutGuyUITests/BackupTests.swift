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

    /// As e2e/local/nudge.spec.ts.
    func testReminderAfterThirtyDaysLaterAndBackup() {
        func launch(day: Int64) {
            app.terminate()
            app.launchEnvironment["WORKOUT_TEST_NOW"] = String(1_778_594_400_000 + day * 86_400_000)
            self.launch()
        }
        let reminder = app.staticTexts["backup.nudge"]
        launch(day: 0)
        tap("workout.newProgram")
        let name = app.textFields["Program name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Strength")
        tap("Next: edit program")
        tap("Create program")
        XCTAssertTrue(app.staticTexts["Strength"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(reminder.exists)
        launch(day: 29)
        XCTAssertTrue(app.staticTexts["Strength"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(reminder.exists)

        launch(day: 31)
        XCTAssertTrue(reminder.waitForExistence(timeout: 6))
        tap("backup.nudge.later")
        XCTAssertTrue(reminder.waitForNonExistence(timeout: 5))
        launch(day: 37)
        XCTAssertTrue(app.staticTexts["Strength"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(reminder.exists)

        // Looking at the Backups screen isn't a backup.
        launch(day: 39)
        XCTAssertTrue(reminder.waitForExistence(timeout: 6))
        tap("backup.nudge.open")
        XCTAssertTrue(app.buttons["Export to Files"].waitForExistence(timeout: 5))
        tap("Done")
        XCTAssertTrue(reminder.waitForExistence(timeout: 5))
        tap("backup.nudge.open")
        tap("Export to Files")
        message("Backup saved")
        tap("Done")
        XCTAssertTrue(reminder.waitForNonExistence(timeout: 5))
        launch(day: 68)
        XCTAssertTrue(app.staticTexts["Strength"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(reminder.exists)
        launch(day: 70)
        XCTAssertTrue(reminder.waitForExistence(timeout: 6))
    }

    func testReviewCancelRecheckRetryRestoreAndReopen() {
        launch(["-staleFirstRestore", "-failFirstRestore"])
        openFile()
        XCTAssertTrue(app.staticTexts["Source, Personal phone backup"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Choose account records"].isEnabled)
        tap("Include account records")
        tap("Cancel")
        tap("Done")
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 4))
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
        tap("workout.oneOff")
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
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 4))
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
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 4))
    }

    func testDamagedFileLeavesOriginalUsable() {
        launch(["-damagedBackup"])
        openFile()
        message("Couldn’t open backup")
        tap("Done")
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 4))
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
        XCTAssertTrue(app.buttons["workout.newProgram"].waitForExistence(timeout: 4))
    }
}

extension BackupTests {
    private func createAndShowPrograms() {
        tap("workout.newProgram")
        let field = app.textFields["Program name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Strength")
        tap("Next: edit program")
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
        tap("tab.account")
        tap("workout.files")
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
        tap("tab.account")
        tap("workout.files")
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

extension BackupTests {
    private var goalConfirm: XCUIElement { app.buttons["backup.goals.confirm"].firstMatch }

    private func seedGoalFile(multiple: Bool = false) {
        launch(["-localGoalFile"] + (multiple ? ["-multipleGoals"] : []))
        openFile()
        confirm()
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 6))
        tap("Done")
        checkStoredGoal(weight: 60, merged: false)
        app.terminate()
    }

    private func checkStoredGoal(weight: Int, merged: Bool) {
        app.expandWorkoutDay("Monday")
        XCTAssertTrue(app.staticTexts["Set 1 · \(weight) kg × 8 · Manual"].waitForExistence(timeout: 5))
        // Logged sets leave the program's open-set list. Set 2 was logged
        // here. Set 3 is logged only in the second file.
        XCTAssertFalse(app.staticTexts["Set 2 · 40 kg × 8"].exists)
        XCTAssertEqual(app.staticTexts["Set 3 · 40 kg × 8"].exists, !merged)
    }

    private func startGoalReview() {
        openFile()
        tap("Include account records")
        confirm()
        XCTAssertTrue(app.navigationBars["Review goals"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Restore records"].exists)
    }

    private func goalChoice(_ side: String, group: Int = 0) -> XCUIElement {
        let row = app.buttons["backup.goals.\(group).\(side)"].firstMatch
        for _ in 0..<3 {
            if row.exists, row.isHittable, row.frame.maxY < goalConfirm.frame.minY - 35 { break }
            app.swipeUp()
        }
        XCTAssertTrue(row.exists)
        return row
    }

    private func checkComparison(_ side: String, group: Int = 0, includes: [String]) {
        let detail = app.descendants(matching: .any)["backup.goals.\(group).\(side).set.1"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 4))
        for text in includes { XCTAssertTrue(detail.label.contains(text), detail.label) }
    }

    func testGoalReviewIncomingStaleRetryAndRelaunch() {
        seedGoalFile()
        launch(["-incomingGoalFile", "-staleGoalRestore", "-failGoalRestore"])
        startGoalReview()
        XCTAssertFalse(goalConfirm.isEnabled)
        let local = goalChoice("local")
        XCTAssertFalse(local.isSelected)
        XCTAssertTrue(local.label.contains("Strength, Press, week 1"))
        checkComparison("local", includes: ["60 kg · 8 reps", "Manual · 60 kg", "Continues into later weeks",
                                             "Generated base · 40 kg · 8 reps"])
        let backup = goalChoice("incoming")
        XCTAssertFalse(backup.isSelected)
        checkComparison("incoming", includes: ["80 kg · 8 reps", "This week only"])
        backup.tap()
        XCTAssertTrue(goalConfirm.isEnabled)
        goalConfirm.tap()
        message("Preview updated")
        XCTAssertTrue(app.buttons["Include account records"].isSelected)
        confirm() // The owner toggle and selection both need fresh confirmation.
        XCTAssertTrue(app.navigationBars["Review goals"].waitForExistence(timeout: 6))
        XCTAssertFalse(goalConfirm.isEnabled)
        let refreshed = goalChoice("incoming")
        XCTAssertFalse(refreshed.isSelected)
        refreshed.tap()
        goalConfirm.tap()
        let alert = app.alerts["Couldn’t restore backup"]
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        alert.buttons["Retry"].tap()
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.staticTexts["backup.restored"].label, "Restored 3 records")
        tap("Done")
        checkStoredGoal(weight: 80, merged: true)
        app.terminate()
        launch(["-incomingGoalFile"])
        checkStoredGoal(weight: 80, merged: true)
        openFile()
        tap("Include account records")
        XCTAssertTrue(app.buttons["Nothing to restore"].waitForExistence(timeout: 5))
    }

    func testGoalReviewCancelAndKeepLocalAcrossReopen() {
        seedGoalFile()
        launch(["-incomingGoalFile"])
        startGoalReview()
        goalChoice("incoming").tap()
        tap("Cancel")
        tap("Done")
        checkStoredGoal(weight: 60, merged: false)
        app.terminate()
        launch(["-incomingGoalFile"])
        checkStoredGoal(weight: 60, merged: false)
        startGoalReview()
        XCTAssertFalse(goalConfirm.isEnabled)
        goalChoice("local").tap()
        goalConfirm.tap()
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 6))
        tap("Done")
        checkStoredGoal(weight: 60, merged: true)
        app.terminate()
        launch(["-incomingGoalFile"])
        checkStoredGoal(weight: 60, merged: true)
        openFile()
        tap("Include account records")
        XCTAssertTrue(app.buttons["Nothing to restore"].waitForExistence(timeout: 5))
    }

    func testGoalReviewEachWeekNeedsAChoice() {
        seedGoalFile(multiple: true)
        launch(["-incomingGoalFile", "-multipleGoals"])
        startGoalReview()
        let positions = ["Day 1 (Monday) · Exercise 1", "Day 1 (Monday) · Exercise 2", "Day 2 (Thursday) · Exercise 1"]
        for (index, position) in positions.enumerated() {
            let local = goalChoice("local", group: index)
            let header = app.staticTexts["backup.goals.\(index).header"].firstMatch
            XCTAssertTrue(header.label.contains(position), header.label)
            XCTAssertTrue(local.label.contains("Press, week 1, \(position)"), local.label)
            if index == 0 { local.tap() }
            if index == 1 {
                checkComparison("local", group: index, includes: ["60 lb / side · 8 reps / side",
                    "Manual · 60 lb / side", "Generated base · 40 lb / side · 8 reps / side"])
            }
            XCTAssertFalse(goalConfirm.isEnabled)
            let backup = goalChoice("incoming", group: index)
            XCTAssertTrue(backup.label.contains("Press, week 1, \(position)"), backup.label)
            if index == 1 {
                checkComparison("incoming", group: index, includes: ["0 lb / side · 8 reps / side · 30 sec / side", "Generated"])
            }
            if index > 0 { backup.tap() }
        }
        XCTAssertTrue(goalConfirm.isEnabled)
        goalConfirm.tap()
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 6))
        tap("Done")
        checkStoredGoal(weight: 60, merged: true)
        XCTAssertTrue(app.staticTexts["Set 1 · 0 lb × 8"].waitForExistence(timeout: 5))
        // The expanded Monday card can push Thursday out of the lazy list.
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'workout.preview.' AND label CONTAINS 'Monday'")).firstMatch.tap()
        app.expandWorkoutDay("Thursday")
        let thursday = app.staticTexts["Set 1 · 80 lb × 8 · Manual"]
        if !thursday.exists { app.swipeUp() }
        XCTAssertTrue(thursday.waitForExistence(timeout: 5))
    }

    func testGoalReviewBlocksDifferentPerSideCounting() {
        seedGoalFile()
        launch(["-incomingGoalFile", "-changedCounting"])
        startGoalReview()
        let message = app.descendants(matching: .any)["backup.goals.blocked"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.label.contains("Per-side settings differ"), message.label)
        XCTAssertFalse(goalConfirm.exists)
        XCTAssertFalse(app.buttons["backup.goals.0.local"].exists)
        XCTAssertFalse(app.buttons["backup.goals.0.incoming"].exists)
        checkComparison("local", includes: ["60 kg · 8 reps"])
        checkComparison("incoming", includes: ["80 kg / side · 8 reps"])
        tap("Cancel")
        tap("Done")
        checkStoredGoal(weight: 60, merged: false)
    }

    func testGoalReviewBlockedLogCanOnlyCancel() {
        seedGoalFile()
        launch(["-incomingGoalFile", "-competingLog"])
        startGoalReview()
        XCTAssertTrue(app.descendants(matching: .any)["backup.goals.blocked"].waitForExistence(timeout: 5))
        XCTAssertFalse(goalConfirm.exists)
        XCTAssertFalse(app.buttons["backup.goals.0.local"].exists)
        XCTAssertFalse(app.buttons["backup.goals.0.incoming"].exists)
        tap("Cancel")
        tap("Done")
        checkStoredGoal(weight: 60, merged: false)
    }
}

extension BackupTests {
    func testProgramFileDistinguishesLegacyEndAndTemplate() {
        for (kind, action) in [("Ended", "Import as ended"), ("Template", "Import template")] {
            app.launchEnvironment["WORKOUT_TEST_PROGRAM"] = kind
            launch()
            tap("tab.account")
            tap("workout.files")
            tap("Import from Files")
            tap(action)
            message("Program imported")
            let entry = app.buttons["program.export.0"]
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            XCTAssertTrue((entry.value as? String)?.contains(kind) == true)
            app.terminate()
        }
    }
}

extension BackupTests {
    func testProgramResultsWeightAndRepCountingAfterRestore() {
        launch(["-resultsFile"])
        openFile()
        confirm()
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 6))
        tap("Done")
        app.terminate()
        launch()
        tap("workout.programs")
        tap("Ended strength program, Winter")
        tap("Program results")
        let row = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Bent-over dumbbell row")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        for text in ["15 kg per side", "20 kg per side", "Change · +5 kg per side"] {
            XCTAssertTrue(row.label.contains(text), row.label)
        }
        tap("Start next program")
        tap("Summer · Template · 2 weeks")
        app.swipeUp()
        let weight = app.textFields["next.weight.Lift.1"]
        XCTAssertTrue(weight.waitForExistence(timeout: 5))
        XCTAssertEqual(weight.value as? String, "12")
        XCTAssertTrue(weight.label.contains("kg per side"))
        XCTAssertTrue(app.staticTexts["Excluded sets logged with total weight."].exists)
        XCTAssertTrue(app.staticTexts["Original weight 12 kg per side"].exists)
        XCTAssertTrue(app.staticTexts["Excluded sets logged with total reps."].exists)
        XCTAssertTrue(app.staticTexts["No original weight. Enter a weight or leave blank."].exists)
        XCTAssertTrue(app.textFields["next.weight.Lift.2"].label.contains("reps per side"))
    }
}

extension BackupTests {
    func testAccountSettingsCancelAndCommittedRestoreReturnsToWorkout() {
        launch()
        tap("tab.account")
        tap("account.plates")
        XCTAssertTrue(app.buttons["45 lb bar"].waitForExistence(timeout: 5))
        tap("Cancel")
        XCTAssertTrue(app.buttons["tab.account"].isSelected)
        tap("account.backups")
        tap("Restore from Files")
        tap("Skip account records")
        confirm()
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 6))
        tap("Done")
        XCTAssertTrue(app.staticTexts["Restored strength"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tab.workout"].isSelected)
        tap("tab.progress")
        XCTAssertFalse(app.staticTexts["Restored strength"].exists)
        XCTAssertFalse(app.buttons["workout.oneOff"].exists)
    }
}
