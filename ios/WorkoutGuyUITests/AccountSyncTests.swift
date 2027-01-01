import XCTest

/// #120 account shell against the Debug-only synthetic provider and record
/// server (WorkoutSync/SyntheticAccount.swift). Identities are on
/// example.invalid, the code is 000000, and -checkOfflineLaunch still blocks
/// every real network request. Release builds contain none of this.
@MainActor
final class AccountSyncTests: XCTestCase {
    private let app = XCUIApplication()
    private let scope = UUID().uuidString

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = scope
        app.launchArguments = ["-checkOfflineLaunch", "-syntheticAccount", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US"] + flags
        app.launch()
        let header = app.staticTexts["home.title"]
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        XCTAssertEqual(header.value as? String, "Network guard active")
    }

    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 8), id, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 6), id, line: line)
        app.letAlertOpen()
        button.tap()
    }

    /// Taps a button of the page that checks for a person. iOS 27 once took more than eight seconds to
    /// load it on GitHub's Macs. The app waits 30.
    private func tapInCheck(_ name: String, line: UInt = #line) {
        XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 30), name, line: line)
        tap(name, line: line)
    }

    private func type(_ text: String, into id: String, line: UInt = #line) {
        let field = app.textFields[id].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6), id, line: line)
        field.focus()
        field.typeText(text)
    }

    private func see(_ label: String, timeout: TimeInterval = 8, line: UInt = #line) {
        let match = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: timeout), label, line: line)
    }

    private func never(_ label: String, line: UInt = #line) {
        let match = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        XCTAssertFalse(match.exists, label, line: line)
    }

    /// Runs every accessibility check on what's on screen. Contrast goes first:
    /// the other checks change the text size, which can move a scrolled page.
    /// It also fails text that's cut off where the page meets the title bar or
    /// the footer, so on a page with a `footer` that text is left out.
    private func audit(_ screen: String, footer: [XCUIElement] = [], line: UInt = #line) throws {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = screen
        add(picture)
        // On a scrolling page, the text that never moves.
        var fixed = [String](), top = CGFloat.zero, bottom = app.frame.maxY
        for element in footer {
            fixed.append(element.label)
            bottom = min(bottom, element.frame.minY - 16)
        }
        if !footer.isEmpty {
            let bar = app.navigationBars["Review goals"]
            fixed += ["Review goals", bar.buttons.firstMatch.label]
            top = bar.frame.maxY + 32 // The page fades out below the bar too, from iOS 26 on.
        }
        var found = [String]()
        for checks in [XCUIAccessibilityAuditType.contrast, .all.subtracting(.contrast)] {
            try app.performAccessibilityAudit(for: checks) { issue in
                // Read here: Xcode 26 won't let the `??` below hold on to the issue.
                let problem = issue.compactDescription, details = issue.detailedDescription
                let element = issue.element.flatMap { $0.exists ? $0 : nil }
                if checks == .contrast, let element, !fixed.contains(element.label),
                   element.frame.minY < top || element.frame.maxY > bottom { return true }
                found.append("\(problem): \(element?.label ?? details)")
                return true
            }
        }
        XCTAssertEqual(found, [], screen, line: line)
    }

    private func signIn(_ email: String) {
        tap("tab.account")
        tap("account.signIn")
        type(email, into: "signIn.email")
        tap("signIn.send")
        XCTAssertTrue(app.staticTexts["signIn.sent"].waitForExistence(timeout: 6))
        type("000000", into: "signIn.code")
        tap("signIn.verify")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 10))
    }

    func testSyntheticAccountRequiresOfflineGuard() {
        // Always isolate storage, even when deliberately omitting the guard.
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-syntheticAccount", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap("tab.account")
        see("Your workouts are stored on this iPhone.")
        XCTAssertFalse(app.buttons["account.signIn"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["account.syncCard"].exists)
    }

    func testEmailSignInShowsOnlyTheAccountThenSignOutReturnsToAnEmptyLocalSpace() {
        launch()
        never("Program A")
        tap("tab.account")
        see("Your workouts are stored on this iPhone. Signing in adds sync and coaching.")
        signIn("a@example.invalid")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4),
                      "The sign-in keyboard must leave with the sheet")
        tap("tab.workout")
        see("Program A", timeout: 12)
        // All 44 points of the shortcut take taps, not only its text.
        let shortcut = app.buttons["account.openSync"].firstMatch
        XCTAssertTrue(shortcut.waitForExistence(timeout: 6))
        XCTAssertGreaterThanOrEqual(shortcut.frame.height, 44 - 0.001)
        XCTAssertGreaterThanOrEqual(shortcut.frame.width, 44 - 0.001)
        shortcut.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap()
        XCTAssertTrue(app.buttons["tab.account"].wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["account.syncStatus"].waitForExistence(timeout: 6))
        XCTAssertEqual(app.descendants(matching: .any)["account.space"].label.contains("My programs"), true)
        tap("account.signOut")
        tap("account.confirmSignOut")
        XCTAssertTrue(app.buttons["account.signIn"].waitForExistence(timeout: 10))
        tap("tab.workout")
        never("Program A")
    }

    /// On iOS 18, a page that opened in the moment the header's height changed took touches only down to
    /// the old height. That left a dead strip above the tab bar, but only on the first page opened after a start.
    func testAccountTakesTouchesDownToTheTabBar() {
        launch()
        signIn("a@example.invalid")
        app.terminate()
        launch()
        // Another change of the header would hide the fault.
        XCTAssertTrue(app.buttons["account.openSync"].firstMatch.wait(for: \.label, toEqual: "Sync: synced", timeout: 12))
        RunLoop.current.run(until: .now.addingTimeInterval(1))
        tap("tab.account")
        let text = app.scrollViews.firstMatch.staticTexts.firstMatch
        XCTAssertTrue(text.settlesOnScreen())
        let before = text.frame.minY
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.midX, dy: app.buttons["tab.account"].firstMatch.frame.minY - 8))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -150)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertLessThan(text.frame.minY, before - 100, "The page must scroll from just above the tab bar")
    }

    func testProgramsSavedBeforeSignInMoveIntoTheAccount() {
        launch()
        tap("tab.workout")
        tap("workout.newProgram")
        type("Strength", into: "Program name")
        tap("Next: edit program")
        tap("Create program")
        see("Strength")
        tap("tab.account")
        tap("account.signIn")
        XCTAssertTrue(app.descendants(matching: .any)["signIn.moves"].waitForExistence(timeout: 6))
        tap("signIn.close")
        signIn("a@example.invalid")
        tap("tab.workout")
        tap("Programs")
        see("Strength", timeout: 12)
        see("Program A")
    }

    private func openSignIn(_ flags: [String]) {
        launch(["-syntheticApple"] + flags)
        tap("tab.account")
        tap("account.signIn")
        XCTAssertTrue(app.buttons["signIn.apple"].waitForExistence(timeout: 8))
    }

    /// Apple's button is at least as large as Google's and comes first.
    /// Closing Apple's sheet leaves the screen as it was, without an alert.
    func testAppleButtonLeadsAndClosingItsSheetIsQuiet() {
        openSignIn(["-syntheticAppleCancel"])
        let apple = app.buttons["signIn.apple"].frame, google = app.buttons["signIn.google"].frame
        XCTAssertGreaterThanOrEqual(apple.height, google.height - 0.5)
        XCTAssertGreaterThanOrEqual(apple.width, google.width - 0.5)
        XCTAssertLessThan(apple.maxY, google.minY)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "apple-sign-in"
        shot.lifetime = .keepAlways
        add(shot)
        tap("signIn.apple")
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["signIn.apple"].isEnabled)
        XCTAssertTrue(app.buttons["signIn.google"].isEnabled)
    }

    func testAppleWithoutAnAccountOnThePhoneSaysWhatToDo() {
        openSignIn(["-syntheticAppleMissing"])
        tap("signIn.apple")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 6))
        see("This iPhone needs an Apple Account")
        app.letAlertOpen()
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["signIn.apple"].isEnabled)
    }

    /// A new account made by Apple is easy to leave for the old one. Kept, it
    /// closes again when the person removes Apple's access.
    func testNewAppleAccountOffersTheOldOneAndClosesWhenAccessIsRemoved() {
        openSignIn([])
        tap("signIn.apple")
        XCTAssertTrue(app.descendants(matching: .any)["onboarding.newApple"].waitForExistence(timeout: 10))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "apple-new-account"
        shot.lifetime = .keepAlways
        add(shot)
        tap("onboarding.otherAccount")
        tap("tab.account")
        tap("account.signIn")
        tap("signIn.apple")
        tap("onboarding.type.individual")
        tap("tab.account")
        XCTAssertTrue(app.descendants(matching: .any)["account.syncStatus"].waitForExistence(timeout: 12))

        app.terminate()
        launch(["-syntheticApple", "-syntheticAppleRevoked"])
        XCTAssertTrue(app.alerts["Apple access was removed"].waitForExistence(timeout: 12))
        app.letAlertOpen()
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["gate.signIn"].waitForExistence(timeout: 6))
    }

    /// Restore a backup while signed out, with set 1 at 60 kg and set 2
    /// logged. The account has 80 kg there and set 3 logged (#109, #111).
    private func signInWithRestoredGoals(_ flags: [String] = []) {
        launch(["-testBackupFiles", "-localGoalFile"])
        tap("home.backups")
        tap("Restore from Files")
        let owner = app.switches["backup.owner"].firstMatch
        for _ in 0..<3 where !owner.exists || !owner.isHittable
            || owner.frame.maxY > app.buttons["Restore records"].frame.minY - 16 { app.swipeUp() }
        owner.switches.firstMatch.tap()
        tap("Restore records")
        app.alerts["Restore to this iPhone?"].buttons["Restore"].tap()
        XCTAssertTrue(app.staticTexts["backup.restored"].waitForExistence(timeout: 6))
        tap("Done")
        app.terminate()
        launch(["-syntheticRestoredGoals"] + flags)
        signIn("restored@example.invalid")
        tap("tab.account")
    }

    private func checkRestoredGoal(weight: Int, merged: Bool) {
        tap("tab.workout")
        app.expandWorkoutDay("Monday")
        XCTAssertTrue(app.staticTexts["Set 1 · \(weight) kg × 8 · Manual"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Set 2 · 40 kg × 8"].exists, "logged on this iPhone")
        XCTAssertEqual(app.staticTexts["Set 3 · 40 kg × 8"].exists, !merged, "logged in the account")
    }

    func testRestoredGoalsCancelRelaunchRefreshAndFinishSync() throws {
        signInWithRestoredGoals()
        XCTAssertTrue(app.buttons["account.reviewGoals"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.descendants(matching: .any)["account.syncStatus"].firstMatch.label, "Sync: review goals")
        tap("tab.workout")
        let shortcut = app.buttons["account.openSync"].firstMatch, name = app.staticTexts["home.title"]
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        XCTAssertEqual(shortcut.frame.height, 44, accuracy: 1, "The status must fit on one line")
        XCTAssertLessThan(name.frame.height, 30, "The name must fit on one line")
        tap("tab.account")
        tap("account.reviewGoals")
        let confirm = app.buttons["account.goals.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        try audit("choosing goals", footer: [app.staticTexts["0 of 1 chosen"], confirm])
        XCTAssertFalse(app.buttons["account.goals.keepBoth"].exists)
        XCTAssertFalse(confirm.isEnabled)
        for (side, weight) in [("local", "60 kg"), ("incoming", "80 kg")] {
            _ = goalRow(side, above: confirm)
            let detail = app.descendants(matching: .any)["account.goals.0.\(side).set.1"].firstMatch
            XCTAssertTrue(detail.waitForExistence(timeout: 4))
            XCTAssertTrue(detail.label.contains(weight), detail.label)
        }
        chooseAccountGoals(confirm)
        XCTAssertTrue(confirm.isEnabled)
        XCTAssertEqual(app.buttons["account.goals.close"].label, "Cancel")
        tap("account.goals.close")
        checkRestoredGoal(weight: 60, merged: false)
        app.terminate()

        // The first confirmation meets a change from another device.
        launch(["-syntheticRestoredGoals", "-staleGoalReview"])
        tap("tab.account")
        tap("account.reviewGoals")
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        XCTAssertFalse(confirm.isEnabled, "choices are not kept after closing")
        chooseAccountGoals(confirm)
        confirm.tap()
        let alert = app.alerts["Goals changed"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["OK"].tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        XCTAssertFalse(confirm.isEnabled, "the refreshed review needs a new choice")
        chooseAccountGoals(confirm)
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))
        let status = app.descendants(matching: .any)["account.syncStatus"].firstMatch
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Sync: synced", timeout: 12), status.label)
        XCTAssertFalse(app.buttons["account.reviewGoals"].exists)
        checkRestoredGoal(weight: 80, merged: true)
    }

    private func goalRow(_ side: String, above confirm: XCUIElement) -> XCUIElement {
        let row = app.buttons["account.goals.0.\(side)"].firstMatch
        for _ in 0..<3 where !row.exists || !row.isHittable || row.frame.maxY > confirm.frame.minY - 35 {
            // A keyboard can lift the fixed footer into the path of an app-wide swipe.
            let local = app.buttons["account.goals.0.local"].firstMatch
            if local.settlesOnScreen() { local.swipeUp(velocity: .slow) }
            else { app.swipeUp() }
        }
        XCTAssertTrue(row.exists, side)
        XCTAssertTrue(row.isHittable, side)
        XCTAssertLessThanOrEqual(row.frame.maxY, confirm.frame.minY - 35, side)
        return row
    }

    private func chooseAccountGoals(_ confirm: XCUIElement) { goalRow("incoming", above: confirm).tap() }

    func testBlockedRestoredGoalsExplainWhatToDoAndKeepTraining() {
        signInWithRestoredGoals(["-changedCounting"])
        tap("account.reviewGoals")
        let message = app.descendants(matching: .any)["account.goals.blocked"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 6))
        XCTAssertTrue(message.label.contains("Per-side settings differ"), message.label)
        see("make Sides match")
        XCTAssertEqual(app.buttons["account.goals.close"].label, "Close")
        XCTAssertTrue(app.buttons["account.goals.keepBoth"].exists)
        XCTAssertFalse(app.buttons["account.goals.confirm"].exists)
        XCTAssertFalse(app.buttons["account.goals.0.local"].exists)
        tap("account.goals.checkAgain")
        XCTAssertTrue(app.buttons["account.goals.checkAgain"].waitForExistence(timeout: 8))
        XCTAssertTrue(message.exists)
        tap("account.goals.close")
        checkRestoredGoal(weight: 60, merged: false)
        tap("tab.account")
        XCTAssertTrue(app.buttons["account.reviewGoals"].waitForExistence(timeout: 6))
    }

    /// Opens the review from the sync shortcut in the header.
    private func openGoalReviewWithLargeText(_ flags: [String]) {
        signInWithRestoredGoals(flags)
        let review = app.buttons["account.reviewGoals"]
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        app.terminate()
        launch(["-syntheticRestoredGoals", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"] + flags)
        let shortcut = app.buttons["account.openSync"].firstMatch
        XCTAssertTrue(shortcut.wait(for: \.label, toEqual: "Sync: review goals", timeout: 10))
        XCTAssertEqual(shortcut.frame.height, 44, accuracy: 1, "The status must fit on one line")
        XCTAssertGreaterThanOrEqual(shortcut.frame.minY, app.staticTexts["home.title"].frame.maxY)
        shortcut.tap()
        XCTAssertTrue(review.waitForExistence(timeout: 6))
        for _ in 0..<3 where !review.settlesOnScreen() { app.swipeUp(velocity: .slow) }
        review.tap()
    }

    func testChoosingGoalsWithLargeText() throws {
        openGoalReviewWithLargeText([])
        let confirm = app.buttons["account.goals.confirm"], count = app.staticTexts["0 of 1 chosen"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        try audit("choosing goals", footer: [count, confirm])
        for side in ["local", "incoming"] {
            XCTAssertGreaterThanOrEqual(goalRow(side, above: count).frame.height, 44 - 0.001)
        }
        try audit("choosing goals, further down", footer: [count, confirm])
    }

    @discardableResult private func showKeepBoth(above check: XCUIElement) -> XCUIElement {
        let copy = app.buttons["account.goals.keepBoth"]
        for _ in 0..<6 where !copy.settlesOnScreen() || copy.frame.maxY > check.frame.minY { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(copy.isHittable)
        XCTAssertLessThanOrEqual(copy.frame.maxY, check.frame.minY + 0.01)
        return copy
    }

    func testKeepingBothCopiesWithLargeText() throws {
        openGoalReviewWithLargeText(["-changedCounting"])
        let check = app.buttons["account.goals.checkAgain"]
        XCTAssertTrue(check.waitForExistence(timeout: 6))
        try audit("a review that choosing can't settle", footer: [check])
        showKeepBoth(above: check)
        try audit("keeping both copies", footer: [check])
        showKeepBoth(above: check).tap()
        XCTAssertTrue(app.staticTexts["account.goals.copyQuestion"].waitForExistence(timeout: 5))
        try audit("the question before copying")
    }

    func testBlockedRestoredGoalsKeepBothAndSyncAfterRelaunch() throws {
        signInWithRestoredGoals(["-changedCounting"])
        tap("account.reviewGoals")
        let name = app.staticTexts["account.goals.copy.0"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 6))
        let expected = name.label
        XCTAssertTrue(expected.contains(" (device copy "), expected)
        let check = app.buttons["account.goals.checkAgain"]
        let copy = showKeepBoth(above: check)
        XCTAssertGreaterThanOrEqual(copy.frame.height, 44 - 0.01)
        try audit("keeping both copies", footer: [check])
        showKeepBoth(above: check).tap()
        let question = app.staticTexts["account.goals.copyQuestion"]
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        XCTAssertEqual(question.label, "Keep both copies and sync?")
        try audit("the question before copying")
        let cancel = app.buttons["account.goals.cancelCopy"]
        XCTAssertEqual(cancel.label, "Cancel")
        XCTAssertGreaterThanOrEqual(cancel.frame.height, 44 - 0.001)
        cancel.tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(copy.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(name.label, expected)
        XCTAssertTrue(check.isEnabled)
        copy.tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        // Use the full sheet height for the downward swipe from the title.
        let start = question.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(copy.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(name.label, expected)
        copy.tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        let accept = app.buttons["account.goals.confirmCopy"]
        XCTAssertEqual(accept.label, "Create copies and sync")
        XCTAssertGreaterThanOrEqual(accept.frame.height, 44 - 0.001)
        accept.tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        XCTAssertTrue(copy.waitForNonExistence(timeout: 10))
        let status = app.descendants(matching: .any)["account.syncStatus"].firstMatch
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Sync: synced", timeout: 12), status.label)
        XCTAssertFalse(app.buttons["account.reviewGoals"].exists)
        app.terminate()
        launch(["-syntheticRestoredGoals", "-changedCounting"])
        tap("workout.programs")
        see(expected)
    }

    func testSwitchingAccountsNeverShowsThePreviousAccount() {
        launch()
        signIn("a@example.invalid")
        tap("tab.workout")
        see("Program A", timeout: 12)
        tap("tab.account")
        tap("account.signOut")
        tap("account.confirmSignOut")
        signIn("b@example.invalid")
        tap("tab.workout")
        see("Program B", timeout: 12)
        never("Program A")
    }

    func testPrivateMeasurementsFollowTheSignedInOwner() {
        launch()
        signIn("a@example.invalid")
        tap("tab.workout")
        see("Program A", timeout: 12)
        tap("tab.progress")
        tap("muscles.history")
        let log = app.buttons["body.log"]
        XCTAssertTrue(log.waitForExistence(timeout: 8))
        for _ in 0..<6 where !log.settlesOnScreen() {
            if let frame = try? log.snapshot().frame, !frame.isEmpty, frame.midY < app.frame.midY { app.swipeDown(velocity: .slow) }
            else { app.swipeUp(velocity: .slow) }
        }
        XCTAssertTrue(log.settlesOnScreen())
        tap("body.log")
        type("81", into: "body.weight")
        tap("body.save")
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "body.entry.")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        XCTAssertTrue(row.label.contains("81"))
        tap("tab.account")
        tap("account.syncNow")
        let status = app.descendants(matching: .any)["account.syncStatus"].firstMatch
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Sync: synced", timeout: 12))
        tap("account.signOut")
        tap("account.confirmSignOut")
        signIn("b@example.invalid")
        tap("tab.workout")
        see("Program B", timeout: 12)
        tap("tab.progress")
        tap("muscles.history")
        XCTAssertTrue(app.staticTexts["body.empty"].waitForExistence(timeout: 8))
        XCTAssertFalse(row.exists)
    }

    func testSettingChangeIsSentShortlyAfterTheEdit() {
        // The synthetic server refuses settings. This notice before the
        // periodic sync shows that an edit actually scheduled a push.
        launch(["-syntheticRefuseSettings"])
        signIn("a@example.invalid")
        tap("tab.workout")
        see("Program A", timeout: 12)
        tap("tab.account")
        let refused = app.staticTexts["account.refused"]
        XCTAssertFalse(refused.exists)
        let id = "settings.unit.kg"
        let unit = app.buttons[id]
        for _ in 0..<6 where !unit.settlesOnScreen() { editSurface(for: id).swipeUp(velocity: .slow) }
        XCTAssertTrue(unit.settlesOnScreen())
        tap(id)
        XCTAssertTrue(refused.waitForExistence(timeout: 10))
        // The person learns what it was, why, and when the last sync finished.
        XCTAssertEqual(refused.label, "1 change couldn’t sync")
        XCTAssertEqual(app.staticTexts["account.refusedChange"].label, "Your settings: the server can’t read it")
        XCTAssertTrue(app.staticTexts["account.lastSynced"].label.hasPrefix("Last synced today "))
    }

    /// The edit is sent about two seconds later, while Undo is still offered.
    func testSignedInSwapAndDiscardOfferUndo() {
        launch()
        signIn("a@example.invalid")
        tap("tab.workout")
        see("Program A", timeout: 12)
        tap("Start A")
        tap("workout.log")
        see("1 of 2 sets logged")
        tap("workout.swap")
        type("Pulldown", into: "Replacement name")
        tap("Done")
        type("15", into: "swap.weight")
        tap("Done")
        tap("Save swap")
        see("Set 1 · 15 kg")
        undo("Row swapped for today.")
        see("Set 2 · 20 kg")
        tap("Workout options")
        tap("Discard workout")
        let alert = app.alerts["Discard this workout?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Discard"].tap()
        undo("Workout discarded.")
        see("1 of 2 sets logged")
        // Tabs are hidden during a workout.
        tap("Workout options")
        tap("Finish early")
        tap("Finish and skip")
        tap("tab.account")
        tap("account.syncNow")
        let status = app.descendants(matching: .any)["account.syncStatus"].firstMatch
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Sync: synced", timeout: 12))
        XCTAssertFalse(app.staticTexts["account.refused"].exists)
    }

    private func undo(_ notice: String, line: UInt = #line) {
        let text = app.staticTexts["correction.notice"]
        XCTAssertTrue(text.waitForExistence(timeout: 5), notice, line: line)
        XCTAssertEqual(text.label, notice, line: line)
        app.buttons["correction.undo"].tap()
        XCTAssertTrue(app.staticTexts["Change undone."].waitForExistence(timeout: 5), notice, line: line)
    }

    func testClientsAreNotOfferedNewPrograms() {
        launch()
        signIn("client@example.invalid")
        tap("tab.workout")
        see("Coach plan", timeout: 12)
        tap("Programs")
        see("Coach plan")
        XCTAssertFalse(app.buttons["New program"].exists)
        tap("Current strength program, Coach plan")
        XCTAssertTrue(app.buttons["Program results"].waitForExistence(timeout: 6))
        for action in ["program.edit.selected", "Duplicate", "Delete program"] {
            XCTAssertFalse(app.buttons[action].exists, action)
        }
    }

    /// XCTest can freeze for 60 seconds between steps (#215), so the notice is
    /// held. ProgramLineupTests checks that it leaves after five seconds.
    func testDeletingAProgramWhileSignedInKeepsTrainingOpen() {
        launch(["-holdRecoveryNotice"])
        signIn("a@example.invalid")
        tap("tab.workout")
        see("Program A", timeout: 12)
        tap("Programs")
        tap("Current strength program, Program A")
        let delete = app.buttons["Delete program"]
        for _ in 0..<4 where !delete.exists || !delete.isHittable { app.swipeUp() }
        tap("Delete program")
        see("Program A deleted.")
        XCTAssertTrue(app.buttons["workout.oneOff"].waitForExistence(timeout: 6))
        tap("Undo")
        see("Program A restored.")
    }

    /// Eight-second access tokens. Typed values live only in the open logger,
    /// so they are lost if training closes and reopens, however briefly.
    func testWorkoutStaysOpenAndSavesASetAfterTheTokenExpires() {
        launch(["-syntheticShortSession"])
        signIn("a@example.invalid")
        tap("tab.workout")
        see("Program A", timeout: 12)
        tap("Start A")
        let weight = app.textFields["actual.weight"], reps = app.textFields["actual.reps"]
        type("42.5", into: "actual.weight")
        tap("Done")
        type("8", into: "actual.reps")
        tap("Done")
        // Starting the workout syncs after two seconds and may renew then.
        XCTAssertFalse(weight.waitForNonExistence(timeout: 11), "the workout stays on screen past expiry")
        XCTAssertEqual(weight.value as? String, "42.5")
        XCTAssertEqual(reps.value as? String, "8")
        logSet()
        XCTAssertTrue(app.buttons["Undo last set"].waitForExistence(timeout: 5))
        // The next set is typed before the sync that the first one starts,
        // and is still there after it and after another expiry.
        type("9", into: "actual.reps")
        tap("Done")
        XCTAssertFalse(reps.waitForNonExistence(timeout: 11), "the workout stays on screen while syncing")
        XCTAssertEqual(reps.value as? String, "9")
        XCTAssertTrue(app.buttons["Undo last set"].exists)
        // A foreground sync renews again.
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(reps.waitForExistence(timeout: 8))
        XCTAssertFalse(reps.waitForNonExistence(timeout: 3))
        XCTAssertEqual(reps.value as? String, "9")
        logSet()
        tap("Finish workout")
        tap("tab.account")
        let status = app.descendants(matching: .any)["account.syncStatus"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 6))
        // Shown only when nothing is waiting or refused.
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Sync: synced", timeout: 12),
                      "\(status.label) \(String(describing: status.value))")
    }

    private func logSet(line: UInt = #line) {
        let log = app.buttons["workout.log"]
        if !log.isHittable { app.swipeUp(velocity: .slow) }
        tap("workout.log", line: line)
    }

    func testNewAccountChoosesATypeThenOpensItsOwnPrograms() {
        launch()
        signIn("new@example.invalid")
        XCTAssertTrue(app.staticTexts["onboarding.heading"].waitForExistence(timeout: 10))
        tap("onboarding.type.individual")
        XCTAssertTrue(app.descendants(matching: .any)["account.gate"].waitForNonExistence(timeout: 12))
        never("Program A")
    }

    func testColdLaunchPullsPeerEditWithoutAnotherForegroundOrTap() {
        launch()
        signIn("a@example.invalid")
        tap("tab.workout")
        see("Program A", timeout: 12)
        app.terminate()

        // Only the synthetic server has the new name. Showing the cached
        // program or tapping Sync now would hide a missed launch sync.
        launch(["-syntheticPeerRename"])
        see("Winter training", timeout: 8)
        never("Program A")
    }

    private var notice: XCUIElement { app.descendants(matching: .any)["account.offlineNotice"].firstMatch }

    /// Loaded once, then closed.
    private func signInAndLoad(_ email: String = "a@example.invalid", _ program: String = "Program A") {
        launch()
        signIn(email)
        tap("tab.workout")
        see(program, timeout: 12)
        app.terminate()
    }

    func testStoppedFirstLoadSaysSoAndTryAgainOpensTraining() {
        launch(["-syntheticLoadFails"])
        signIn("a@example.invalid")
        let stopped = app.descendants(matching: .any)["gate.loadingStopped"]
        XCTAssertTrue(stopped.waitForExistence(timeout: 12))
        XCTAssertFalse(app.descendants(matching: .any)["gate.loading"].exists)
        never("Program A")
        tap("gate.retry")
        tap("tab.workout")
        see("Program A", timeout: 12)
        XCTAssertFalse(stopped.exists)
    }

    func testStoppedFirstLoadCanSignOut() {
        launch(["-syntheticLoadFails"])
        signIn("a@example.invalid")
        XCTAssertTrue(app.descendants(matching: .any)["gate.loadingStopped"].waitForExistence(timeout: 12))
        tap("gate.signOut")
        tap("account.confirmSignOut")
        XCTAssertTrue(app.buttons["account.signIn"].waitForExistence(timeout: 12))
        tap("tab.workout")
        XCTAssertFalse(app.descendants(matching: .any)["account.gate"].exists)
        never("Program A")
    }

    /// Nothing else syncs before the five-minute timer.
    func testStoppedFirstLoadRetriesByItself() {
        launch(["-syntheticLoadFailsOnce"])
        signIn("a@example.invalid")
        XCTAssertTrue(app.buttons["tab.workout"].waitForExistence(timeout: 45))
        tap("tab.workout")
        see("Program A")
    }

    /// `launch` waits for the home title, which an open workout or alert hides.
    private func relaunch(_ flags: [String]) {
        app.launchArguments = ["-checkOfflineLaunch", "-syntheticAccount", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US"] + flags
        app.launch()
    }

    private func waitForSync(line: UInt = #line) {
        tap("tab.account", line: line)
        let status = app.descendants(matching: .any)["account.syncStatus"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 8), line: line)
        // Shown only when nothing is waiting or refused.
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Sync: synced", timeout: 12), status.label, line: line)
    }

    func testOfflineRelaunchTrainsAcrossACloseAndSyncsOnReconnect() {
        signInAndLoad()
        launch(["-syntheticServerOffline"])
        see("Program A")
        XCTAssertTrue(notice.waitForExistence(timeout: 8))
        XCTAssertTrue(notice.label.contains("Changes are saved on this iPhone and will sync"), notice.label)
        keepScreenshot("offline-home")
        tap("Start A")
        logSet()
        see("1 of 2 sets logged")
        app.terminate()

        // Closed in the middle of the workout. It opens where it was.
        relaunch(["-syntheticServerOffline"])
        see("1 of 2 sets logged")
        XCTAssertTrue(notice.waitForExistence(timeout: 8))
        keepScreenshot("offline-workout")
        logSet()
        tap("Finish workout")
        tap("tab.account")
        let status = app.descendants(matching: .any)["account.syncStatus"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        XCTAssertEqual(status.label, "Sync: offline")
        XCTAssertTrue((status.value as? String ?? "").contains("changes waiting"))
        keepScreenshot("offline-account")
        app.terminate()

        launch(["-syntheticServerOnline"])
        waitForSync()
        XCTAssertFalse(notice.exists)
    }

    func testStalledServerNeverHoldsUpTraining() {
        signInAndLoad()
        launch(["-syntheticServerStalled"])
        see("Program A")
        tap("Start A")
        logSet()
        see("1 of 2 sets logged")
    }

    func testExpiredSessionStillOpensOfflineAndRenewsLater() {
        let issued = Int64(Date.now.timeIntervalSince1970 * 1000)
        app.launchEnvironment["WORKOUT_TEST_NOW"] = String(issued)
        launch(["-syntheticShortSession"])
        signIn("a@example.invalid")
        tap("tab.workout")
        see("Program A", timeout: 12)
        app.terminate()

        // Move the fixture clock past the eight-second session without sleeping.
        app.launchEnvironment["WORKOUT_TEST_NOW"] = String(issued + 60_000)
        launch(["-syntheticServerOffline"])
        see("Program A")
        XCTAssertTrue(notice.waitForExistence(timeout: 8))
        app.terminate()
        launch(["-syntheticServerOnline"])
        waitForSync()
    }

    func testSessionRevokedWhileOfflineKeepsUnsentWorkForItsOwner() {
        signInAndLoad()
        launch(["-syntheticServerOffline"])
        tap("Start A")
        logSet()
        see("1 of 2 sets logged")
        app.terminate()

        launch(["-syntheticServerOnline", "-syntheticRevoke"])
        let gate = app.descendants(matching: .any)["gate.signInAgain"]
        XCTAssertTrue(gate.waitForExistence(timeout: 10))
        XCTAssertTrue(gate.label.contains("Changes that haven’t synced are still on this iPhone"), gate.label)
        never("sets logged")
        keepScreenshot("offline-revoked")
        // Someone else can't open them.
        tap("gate.signIn")
        finishSignIn("b@example.invalid")
        XCTAssertTrue(app.alerts["Can’t sign in here yet"].waitForExistence(timeout: 8))
        app.letAlertOpen()
        app.alerts.buttons["OK"].tap()
        never("sets logged")
        finishSignIn("a@example.invalid")
        see("1 of 2 sets logged", timeout: 12)
    }

    func testRemovedFromASpaceWhileOfflineSaysWhatHappenedToUnsentWork() {
        signInAndLoad("client@example.invalid", "Coach plan")
        launch(["-syntheticServerOffline"])
        see("Coach plan")
        see("Training with coach@example.invalid")
        app.terminate()
        relaunch(["-syntheticServerOnline", "-syntheticRemoved"])
        let alert = app.alerts["Space no longer available"]
        XCTAssertTrue(alert.waitForExistence(timeout: 12))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@",
            "including any changes that hadn’t synced")).firstMatch.exists)
        keepScreenshot("offline-removed")
        app.letAlertOpen()
        alert.buttons["OK"].tap()
        never("Coach plan")
    }

    private func finishSignIn(_ email: String) {
        let field = app.textFields["signIn.email"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        if let old = field.value as? String, old.contains("@example.invalid") {
            field.focus(atEnd: true)
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        type(email, into: "signIn.email")
        tap("signIn.send")
        XCTAssertTrue(app.staticTexts["signIn.sent"].waitForExistence(timeout: 6))
        type("000000", into: "signIn.code")
        tap("signIn.verify")
    }

    private func keepScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testRevokedSessionAsksToSignInAgainAndShowsNothing() {
        launch()
        signIn("a@example.invalid")
        app.terminate()
        launch(["-syntheticRevoke"])
        XCTAssertTrue(app.descendants(matching: .any)["gate.signInAgain"].waitForExistence(timeout: 10))
        never("Program A")
    }

    func testRemovingAClosedAccountAsksThenOpensLocalTraining() {
        launch()
        signIn("a@example.invalid")
        app.terminate()
        launch(["-syntheticRevoke"])
        tap("gate.remove")
        let alert = app.alerts["Remove account data?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["gate.signInAgain"].exists, "cancelling keeps the account")
        tap("gate.remove")
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        alert.buttons["Remove account data"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["account.gate"].waitForNonExistence(timeout: 10))
        never("Program A")
        tap("tab.account")
        XCTAssertTrue(app.buttons["account.signIn"].waitForExistence(timeout: 6))
    }

    func testGoogleCancellationStaysSignedOut() {
        launch(["-syntheticGoogleCancel"])
        tap("tab.account")
        tap("account.signIn")
        tap("signIn.google")
        XCTAssertTrue(app.alerts["Sign-in cancelled"].waitForExistence(timeout: 6))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["signIn.send"].exists)
    }

    func testGoogleApprovalOpensTheAccount() {
        launch()
        tap("tab.account")
        tap("account.signIn")
        tap("signIn.google")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 10))
        tap("tab.workout")
        see("Program G", timeout: 12)
    }

    func testWrongCodeKeepsTheAttempt() {
        launch()
        tap("tab.account")
        tap("account.signIn")
        type("a@example.invalid", into: "signIn.email")
        tap("signIn.send")
        type("123456", into: "signIn.code")
        tap("signIn.verify")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 6))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.staticTexts["signIn.sent"].exists, "the same attempt stays open")

        // This is the one path that should return keyboard focus to Email.
        tap("signIn.differentEmail")
        let email = app.textFields["signIn.email"]
        XCTAssertTrue(email.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        XCTAssertTrue(app.textFields["signIn.code"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        email.typeText("7")
        email.expectText("a@example.invalid7")
        tap("signIn.close")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
    }

    private func typePassword(_ text: String, line: UInt = #line) {
        let field = app.secureTextFields["signIn.password"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6), line: line)
        field.tap()
        field.typeText(text)
    }

    private func dismissAlert(_ text: String, line: UInt = #line) {
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 6), text, line: line)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists, text, line: line)
        alert.buttons["OK"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 4), line: line)
    }

    func testPasswordSignsInAfterAWrongOneAndGoingBackToACode() {
        launch()
        tap("tab.account")
        tap("account.signIn")
        see("We email you a code, so you don’t need a password.")
        type("coach@example.invalid", into: "signIn.email")
        tap("signIn.usePassword")
        XCTAssertTrue(app.staticTexts["signIn.passwordNote"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["signIn.send"].exists)
        XCTAssertFalse(app.buttons["signIn.withPassword"].isEnabled)
        typePassword("wrong")
        tap("signIn.withPassword")
        dismissAlert("That email and password don’t match.")

        // The email stays and the password doesn't.
        tap("signIn.useCode")
        XCTAssertTrue(app.buttons["signIn.send"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.secureTextFields["signIn.password"].exists)
        XCTAssertEqual(app.textFields["signIn.email"].value as? String, "coach@example.invalid")
        tap("signIn.usePassword")
        XCTAssertTrue(app.secureTextFields["signIn.password"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["signIn.withPassword"].isEnabled, "the wrong password was cleared")
        XCTAssertEqual(app.textFields["signIn.email"].value as? String, "coach@example.invalid")
        typePassword("synthetic-password")
        tap("signIn.withPassword")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 10))
        tap("tab.workout")
        see("Own plan", timeout: 12)
    }

    func testBlockedAccountSaysSoForAPasswordAndACode() {
        launch()
        tap("tab.account")
        tap("account.signIn")
        type("blocked@example.invalid", into: "signIn.email")
        tap("signIn.usePassword")
        typePassword("anything")
        tap("signIn.withPassword")
        let text = "This account is blocked. Write to support@integratedsoftware.dev"
        dismissAlert(text)
        tap("signIn.useCode")
        tap("signIn.send")
        type("000000", into: "signIn.code")
        tap("signIn.verify")
        dismissAlert(text)
        XCTAssertTrue(app.buttons["signIn.send"].waitForExistence(timeout: 6))
    }

    func testPasswordTakesAFreshCheckForEachTry() {
        launch(["-syntheticCaptcha", "-syntheticVerificationPage"])
        tap("tab.account")
        tap("account.signIn")
        type("coach@example.invalid", into: "signIn.email")
        tap("signIn.usePassword")
        typePassword("wrong")
        tap("signIn.withPassword")
        tapInCheck("Complete check")
        dismissAlert("That email and password don’t match.")
        tap("signIn.useCode")
        tap("signIn.usePassword")
        typePassword("synthetic-password")
        tap("signIn.withPassword")
        tapInCheck("Complete check")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 10))
        tap("tab.workout")
        see("Own plan", timeout: 12)
    }

    /// Scrolls the sheet until the whole button is above the keyboard. A tap
    /// on a covered button counts as hittable, and lands on the keyboard.
    private func aboveKeyboard(_ id: String, line: UInt = #line) -> XCUIElement {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 6), id, line: line)
        let keyboard = app.keyboards.firstMatch, screen = app.windows.firstMatch.frame
        let top = app.navigationBars["Sign in"].frame.maxY
        func gap() -> CGFloat {
            // At its end, the page leaves 16 points below its last button.
            let bottom = (keyboard.exists ? keyboard.frame.minY - 12 : screen.maxY - 40), frame = button.frame
            return frame.maxY > bottom ? frame.maxY - bottom : min(0, frame.minY - top)
        }
        for _ in 0..<8 where gap() != 0 {
            let move = max(-250, min(250, gap())), from = move > 0 ? top + 270 : top + 20
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: screen.midX, dy: from))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: screen.midX, dy: from - move - (move > 0 ? 15 : -15))),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertEqual(gap(), 0, id, line: line)
        XCTAssertGreaterThanOrEqual(button.frame.minX, screen.minX, id, line: line)
        XCTAssertLessThanOrEqual(button.frame.maxX, screen.maxX, id, line: line)
        return button
    }

    func testPasswordSignInFitsTheLargestText() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        tap("tab.account")
        revealEdit("account.signIn").tap()
        type("coach@example.invalid", into: "signIn.email")
        aboveKeyboard("signIn.usePassword").tap()
        typePassword("synthetic-password")
        let note = app.staticTexts["signIn.passwordNote"].frame, screen = app.windows.firstMatch.frame
        XCTAssertTrue(note.minX >= screen.minX && note.maxX <= screen.maxX)
        _ = aboveKeyboard("signIn.useCode")
        aboveKeyboard("signIn.withPassword").tap()
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 10))
    }

    func testCaptchaBuildsUseAFreshSyntheticTokenPerStep() {
        launch(["-syntheticCaptcha"])
        signIn("a@example.invalid")
        tap("tab.workout")
        see("Program A", timeout: 12)
    }

    func testEmailVerificationCancelRetryAndFreshCheckForEachStep() {
        launch(["-syntheticCaptcha", "-syntheticVerificationPage"])
        tap("tab.account")
        tap("account.signIn")
        type("a@example.invalid", into: "signIn.email")
        tap("signIn.send")
        tap("verification.cancel")
        XCTAssertTrue(app.buttons["verification.cancel"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.textFields["signIn.email"].value as? String, "a@example.invalid")
        XCTAssertFalse(app.staticTexts["signIn.sent"].exists)

        tap("signIn.send")
        tapInCheck("Expire check")
        XCTAssertTrue(app.staticTexts["verification.failed"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["signIn.sent"].exists)
        tap("verification.retry")
        tapInCheck("Complete check")
        XCTAssertTrue(app.staticTexts["signIn.sent"].waitForExistence(timeout: 6))
        type("000000", into: "signIn.code")
        tap("signIn.verify")
        tap("verification.cancel")
        XCTAssertTrue(app.buttons["verification.cancel"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.textFields["signIn.code"].value as? String, "000000")
        tap("signIn.verify")
        tapInCheck("Complete check")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 10))
        tap("tab.workout")
        see("Program A", timeout: 12)
    }
}

// An edit has returned from SQLite but its view has not handled the result.
// The Debug-only fixture opens B in that interval. B must be able to keep
// using the screen without an alert, a retry or the old account's data.
extension AccountSyncTests {
    private func signInForLateReply(_ edit: String, _ flags: [String] = []) {
        launch(["-lateReply", edit] + flags)
        signIn("a@example.invalid")
        tap("tab.workout")
        see("Program A", timeout: 12)
    }

    private func showsOnlyB(_ leftovers: [String] = [], line: UInt = #line) {
        let tab = app.buttons["tab.workout"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 20), "tab.workout", line: line)
        tab.tap()
        see("Program B", timeout: 12, line: line)
        never("Program A", line: line)
        for text in leftovers { never(text, line: line) }
    }

    // After sign-in, the keyboard can lift the tab bar under an app-wide swipe.
    // Start inside the button's scroll view when it has one.
    private func editSurface(for id: String) -> XCUIElement {
        let form = app.scrollViews.containing(.button, identifier: id).firstMatch
        return form.exists ? form : app
    }

    private func revealEdit(_ id: String, line: UInt = #line) -> XCUIElement {
        let button = app.buttons[id].firstMatch
        for _ in 0..<6 where !button.settlesOnScreen() || button.isUnderHomeBar {
            let surface = editSurface(for: id)
            if button.exists, let frame = try? button.snapshot().frame,
               !frame.isEmpty, frame.midY < app.frame.midY {
                surface.swipeDown(velocity: .slow)
            } else {
                surface.swipeUp(velocity: .slow)
            }
        }
        XCTAssertTrue(button.settlesOnScreen(), id, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 6), id, line: line)
        return button
    }

    func testLateSettingReplyFromThePreviousAccountChangesNothing() {
        signInForLateReply("setting")
        tap("tab.account")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4),
                      "The dismissed sign-in sheet must not cover preferences")
        revealEdit("settings.unit.kg").tap()
        showsOnlyB()
        tap("tab.account")
        XCTAssertFalse(revealEdit("settings.unit.kg").isSelected)
        XCTAssertFalse(app.alerts["Couldn’t save setting"].exists)
    }

    func testLateTimerReplyFromThePreviousAccountChangesNothing() {
        signInForLateReply("timer")
        revealEdit("workout.timers").tap()
        XCTAssertTrue(revealEdit("5s").isSelected)
        revealEdit("3s").tap()
        showsOnlyB()
        XCTAssertFalse(app.buttons["timers.back"].exists)
        revealEdit("workout.timers").tap()
        XCTAssertTrue(revealEdit("5s").isSelected)
    }

    func testLateSkipReplyFromThePreviousAccountChangesNothing() {
        signInForLateReply("skip")
        revealEdit("workout.skip.day").tap()
        showsOnlyB(["skipped"])
        XCTAssertTrue(app.buttons["Start A"].exists)
    }

    func testLateCorrectionReplyFromThePreviousAccountChangesNothing() {
        signInForLateReply("correction")
        tap("Start A")
        revealEdit("workout.log").tap()
        see("1 of 2 sets logged")
        let order = revealEdit("workout.order")
        if order.value as? String == "Collapsed" { order.tap() }
        let correct = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "workout.correct.")).firstMatch
        XCTAssertTrue(correct.waitForExistence(timeout: 6))
        revealEdit(correct.identifier).tap()
        type("22.5", into: "correction.weight")
        tap("Done")
        revealEdit("correction.save").tap()
        showsOnlyB(["set corrected", "sets logged"])
        XCTAssertFalse(app.buttons["correction.undo"].exists)
    }

    func testLateBodyReplyFromThePreviousAccountChangesNothing() {
        signInForLateReply("body")
        tap("tab.progress")
        tap("muscles.history")
        revealEdit("body.log").tap()
        type("80", into: "body.weight")
        tap("body.save")
        showsOnlyB()
        tap("tab.progress")
        tap("muscles.history")
        XCTAssertTrue(app.staticTexts["body.empty"].waitForExistence(timeout: 8))
    }

    func testLateThemeFailureFromThePreviousAccountShowsNothing() {
        signInForLateReply("theme", ["-failFirstTheme"])
        tap("tab.account")
        revealEdit("account.theme").tap()
        revealEdit("theme.option.plum").tap()
        showsOnlyB()
        tap("tab.account")
        revealEdit("account.theme").tap()
        XCTAssertTrue(app.buttons["theme.done"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.alerts["Couldn’t save theme"].waitForExistence(timeout: 2))
        let plum = revealEdit("theme.option.plum")
        XCTAssertFalse(plum.isSelected)
        plum.tap()
        XCTAssertTrue(plum.wait(for: \.isSelected, toEqual: true, timeout: 6))
    }
}
