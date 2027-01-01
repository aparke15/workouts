import XCTest

/// The policy and support links, before and after sign-in (App Review
/// guidelines 1.5 and 5.1.1). Nothing here opens a browser or the network.
@MainActor
final class SupportLinkTests: XCTestCase {
    private let app = XCUIApplication()
    private let scope = UUID().uuidString

    private func launch(_ flags: [String]) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = scope
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        app.launch()
        XCTAssertTrue(app.staticTexts["home.title"].waitForExistence(timeout: 10))
    }

    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 8), id, line: line)
        for _ in 0..<8 where !button.settlesOnScreen() { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(button.isHittable, id, line: line)
        button.tap()
    }

    private func alert(_ title: String, _ text: String, line: UInt = #line) {
        let alert = app.alerts[title]
        XCTAssertTrue(alert.waitForExistence(timeout: 6), title, line: line)
        let message = alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(message.exists, text, line: line)
        app.letAlertOpen()
        alert.buttons["OK"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 4), line: line)
    }

    private let privacy = "https://workout-guy.pages.dev/privacy.html"
    private let support = "https://workout-guy.pages.dev/support.html"

    /// As in a build without account settings, where nobody can sign in.
    func testAccountTabHasPolicySupportEmailAndVersion() {
        launch(["-showLinks"])
        tap("tab.account")
        tap("link.privacy")
        alert("Opens", privacy)
        tap("link.support")
        alert("Opens", support)
        tap("link.email")
        alert("Opens", "mailto:support@integratedsoftware.dev?subject=")
        tap("link.credit")
        alert("Opens", "https://repdb.co")
        let version = app.staticTexts["account.version"]
        XCTAssertNotNil(version.label.range(of: #"^Version \d+\.\d+\.\d+ \(\d+\)$"#, options: .regularExpression), version.label)
    }

    /// RepDB's license asks for this link, in exactly these words.
    func testExerciseDataCreditIsExactAndReachableAtTheLargestTextSize() {
        launch(["-showLinks", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        tap("tab.account")
        let credit = app.otherElements["account.support"].buttons["link.credit"]
        for _ in 0..<40 where !credit.exists || !credit.settlesOnScreen() { app.swipeUp() }
        XCTAssertTrue(credit.isHittable)
        XCTAssertEqual(credit.label, "Exercise data by RepDB (repdb.co)")
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(credit.frame.minX, window.minX)
        XCTAssertLessThanOrEqual(credit.frame.maxX, window.maxX)
        credit.tap()
        alert("Opens", "https://repdb.co")
    }

    /// The simulator has no mail app, so the email link really is refused.
    func testOfflineAndNoMailAppShowTheAddress() {
        launch(["-linksOffline"])
        tap("tab.account")
        tap("link.privacy")
        alert("You’re offline", "workout-guy.pages.dev/privacy.html")
        tap("link.support")
        alert("You’re offline", "workout-guy.pages.dev/support.html")
        tap("link.email")
        alert("Couldn’t open a mail app", "support@integratedsoftware.dev")
    }

    func testPolicyIsReachableBeforeSignInAndFromTheClosedAccount() {
        launch(["-syntheticAccount", "-showLinks"])
        tap("tab.account")
        tap("account.signIn")
        XCTAssertTrue(app.descendants(matching: .any)["signIn.sheet"].waitForExistence(timeout: 6))
        let sheet = app.descendants(matching: .any).matching(identifier: "signIn.sheet").firstMatch
        sheet.buttons["link.privacy"].firstMatch.tap()
        alert("Opens", privacy)
        sheet.buttons["link.support"].firstMatch.tap()
        alert("Opens", support)
        // A new account has no space yet, so the gate covers the tabs.
        let email = app.textFields["signIn.email"].firstMatch
        email.focus()
        email.typeText("new@example.invalid")
        tap("signIn.send")
        let code = app.textFields["signIn.code"].firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 6))
        code.focus()
        code.typeText("000000")
        tap("signIn.verify")
        XCTAssertTrue(app.staticTexts["onboarding.heading"].waitForExistence(timeout: 12))
        tap("link.privacy")
        alert("Opens", privacy)
    }
}
