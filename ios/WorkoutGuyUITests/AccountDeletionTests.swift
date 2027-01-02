import XCTest

/// Deleting the account on the iPhone, against the Debug-only synthetic
/// provider (WorkoutSync/SyntheticAccount.swift). No real network.
@MainActor
final class AccountDeletionTests: XCTestCase {
    private let app = XCUIApplication()
    private let scope = UUID().uuidString

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = scope
        app.launchArguments = ["-checkOfflineLaunch", "-syntheticAccount", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US"] + flags
        app.launch()
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), id, line: line)
        XCTAssertTrue(button.isEnabled || button.wait(for: \.isEnabled, toEqual: true, timeout: 6), id, line: line)
        for _ in 0..<6 where !button.isHittable { app.swipeUp() }
        button.tap()
    }

    private func type(_ text: String, into id: String, line: UInt = #line) {
        let field = app.textFields[id].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8), id, line: line)
        for _ in 0..<6 where !field.isHittable { app.swipeUp() }
        field.tap()
        field.typeText(text)
    }

    private func see(_ label: String, line: UInt = #line) {
        let match = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 12), label, line: line)
    }

    private func never(_ label: String, line: UInt = #line) {
        let match = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        XCTAssertFalse(match.exists, label, line: line)
    }

    private func enterCode(_ email: String) {
        type(email, into: "signIn.email")
        tap("signIn.send")
        XCTAssertTrue(app.staticTexts["signIn.sent"].waitForExistence(timeout: 6))
        type("000000", into: "signIn.code")
        tap("signIn.verify")
        XCTAssertTrue(any("signIn.sheet").waitForNonExistence(timeout: 10))
    }

    private func signIn(_ email: String = "a@example.invalid") {
        tap("tab.account")
        tap("account.signIn")
        enterCode(email)
    }

    private func signInAndSeePrograms() {
        launch()
        signIn()
        tap("tab.workout")
        see("Program A")
        tap("tab.account")
    }

    private func confirmDeletion() {
        tap("account.delete")
        type("delete", into: "delete.typed")
        tap("delete.confirm")
    }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testDeletingNeedsTheTypedWordThenLeavesNothingForTheNextPerson() {
        signInAndSeePrograms()
        tap("account.delete")
        XCTAssertTrue(any("delete.goes").waitForExistence(timeout: 8))
        XCTAssertTrue(any("delete.stays").exists)
        keep("delete-explanation")
        type("remove", into: "delete.typed")
        app.textFields["delete.typed"].firstMatch.expectText("remove")
        XCTAssertFalse(app.buttons["delete.confirm"].isEnabled)
        tap("delete.close")
        tap("tab.workout")
        see("Program A")

        tap("tab.account")
        tap("account.delete")
        type(" Delete ", into: "delete.typed")
        keep("delete-confirm")
        tap("delete.confirm")
        XCTAssertTrue(any("delete.done").waitForExistence(timeout: 12))
        keep("delete-done")
        tap("delete.close")
        XCTAssertTrue(app.buttons["account.signIn"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["account.delete"].exists)
        tap("tab.workout")
        never("Program A")

        signIn("b@example.invalid")
        tap("tab.workout")
        see("Program B")
        never("Program A")
    }

    /// iOS alone would press the button that such a drag starts on (ScrollingEndsPresses.swift).
    func testScrollingFromTheDeleteButtonDeletesNothing() {
        launch()
        signIn()
        tap("account.delete")
        type("delete\n", into: "delete.typed")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        let confirm = app.buttons["delete.confirm"].firstMatch
        for (distance, rest) in [(-20, 0.05), (25, 0.35), (-120, 0.35), (120, 0.05)] as [(CGFloat, TimeInterval)] {
            // On iOS 18 a scroll down by 25 points already moves the button off the screen.
            for _ in 0..<6 where !confirm.settlesOnScreen() || confirm.isUnderHomeBar { app.swipeUp() }
            XCTAssertTrue(confirm.isHittable && confirm.isEnabled, "The next scroll wouldn’t start on the button")
            confirm.drag(by: distance, after: rest)
            RunLoop.current.run(until: .now.addingTimeInterval(1))
            XCTAssertTrue(confirm.exists && confirm.isEnabled, "Scrolling by \(distance) points after \(rest) seconds deleted the account")
        }
        tap("delete.close")
        tap("tab.workout")
        see("Program A")
    }

    func testABackupCanBeSavedBeforeDeleting() {
        launch(["-testBackupFiles"])
        signIn()
        tap("account.delete")
        XCTAssertTrue(any("delete.backup").waitForExistence(timeout: 8))
        tap("Save a backup")
        let saved = app.alerts["Backup saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 12))
        saved.buttons["OK"].tap()
        XCTAssertTrue(saved.waitForNonExistence(timeout: 5))
        keep("delete-backup")
        type("delete", into: "delete.typed")
        tap("delete.confirm")
        XCTAssertTrue(any("delete.done").waitForExistence(timeout: 12))
    }

    func testALostReplyKeepsTrainingClosedUntilTheDeletionIsConfirmed() {
        signInAndSeePrograms()
        app.terminate()
        launch(["-syntheticLostDeletion"])
        tap("tab.account")
        confirmDeletion()
        XCTAssertTrue(any("gate.deleting").waitForExistence(timeout: 12))
        keep("delete-waiting")
        never("Program A")
        app.terminate()

        launch(["-syntheticServerOffline"])
        XCTAssertTrue(any("gate.deleting").waitForExistence(timeout: 12))
        never("Program A")
        app.terminate()

        launch(["-syntheticServerOnline"])
        let notice = app.alerts["Your account was deleted"]
        XCTAssertTrue(notice.waitForExistence(timeout: 12), "The deletion finished without saying so")
        notice.buttons["OK"].tap()
        tap("tab.account")
        XCTAssertTrue(app.buttons["account.signIn"].waitForExistence(timeout: 8))
        tap("tab.workout")
        never("Program A")
    }

    private func signInWithApple() {
        launch(["-syntheticApple"])
        tap("tab.account")
        tap("account.signIn")
        tap("signIn.apple")
        tap("onboarding.type.individual")
        tap("tab.account")
    }

    func testDeletingAnAppleAccountEndsApplesAccessToo() {
        signInWithApple()
        tap("account.delete")
        see("Apple asks you to confirm first")
        keep("delete-apple")
        type("delete", into: "delete.typed")
        tap("delete.confirm")
        XCTAssertTrue(any("delete.done").waitForExistence(timeout: 12))
        never("Apple still lists workout guy")
    }

    /// Closing Apple's sheet never stops the deletion. The way to end Apple's
    /// access by hand is still there when the ending comes after a relaunch.
    func testClosingApplesSheetStillDeletesAndSaysHowToEndItsAccess() {
        signInWithApple()
        app.terminate()
        launch(["-syntheticApple", "-syntheticAppleCancel", "-syntheticLostDeletion"])
        tap("tab.account")
        confirmDeletion()
        XCTAssertTrue(any("gate.deleting").waitForExistence(timeout: 12))
        app.terminate()

        launch(["-syntheticApple", "-syntheticServerOnline"])
        let notice = app.alerts["Your account was deleted"]
        XCTAssertTrue(notice.waitForExistence(timeout: 12))
        XCTAssertTrue(notice.buttons["Show me how"].exists)
        keep("delete-apple-by-hand")
        app.letAlertOpen()
        notice.buttons["OK"].tap()
    }

    func testARefusedDeletionChangesNothing() {
        signInAndSeePrograms()
        app.terminate()
        launch(["-syntheticRefuseDeletion"])
        tap("tab.account")
        confirmDeletion()
        XCTAssertTrue(any("delete.problem").waitForExistence(timeout: 12))
        keep("delete-refused")
        tap("delete.close")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        tap("tab.workout")
        see("Program A")
    }

    func testDeletingNeedsAConnection() {
        signInAndSeePrograms()
        app.terminate()
        launch(["-syntheticOfflineDeletion"])
        tap("tab.account")
        tap("account.delete")
        XCTAssertTrue(any("delete.problem").waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["delete.confirm"].exists)
        tap("delete.close")
        tap("tab.workout")
        see("Program A")
    }

    func testAnAccountDeletedElsewhereClosesAndCanBeRemoved() {
        signInAndSeePrograms()
        app.terminate()
        launch(["-syntheticDeletedElsewhere"])
        XCTAssertTrue(any("gate.deleted").waitForExistence(timeout: 15))
        never("Program A")
        keep("deleted-elsewhere")
        tap("gate.remove")
        let alert = app.alerts["Remove account data?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        XCTAssertFalse(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'delete the account itself'"))
            .firstMatch.exists)
        alert.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove'")).firstMatch.tap()
        tap("tab.account")
        XCTAssertTrue(app.buttons["account.signIn"].waitForExistence(timeout: 10))
        tap("tab.workout")
        never("Program A")
    }
}
