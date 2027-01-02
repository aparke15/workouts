import XCTest

/// The coaching screens over the DEBUG synthetic server (#122).
/// No network, accounts or personal data.
@MainActor
final class CoachingTests: XCTestCase {
    private func launch(_ scenario: String, large: Bool = false, largest: Bool = false,
                        failRiley: Bool = false) throws -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["TZ"] = "America/New_York"
        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
        app.launchArguments = ["-checkOfflineLaunch", "-coachingScenario", scenario,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if large {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        }
        if largest {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        if failRiley { app.launchArguments.append("-coachingFailRileyOnce") }
        app.launch()
        XCTAssertTrue(app.navigationBars["Coaching \(scenario)"].waitForExistence(timeout: 10),
                      "The offline coaching scenario \(scenario) failed to open")
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    private func reveal(_ app: XCUIApplication, _ target: XCUIElement) {
        for _ in 0..<8 where !target.isHittable || target.isUnderHomeBar { app.swipeUp(velocity: .slow) }
    }

    private func screenText(_ app: XCUIApplication) -> String {
        app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
    }

    private func cards(_ app: XCUIApplication) -> String {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'client.open.'")).allElementsBoundByIndex
            .map { "\($0.label): \($0.value ?? "")" }.joined(separator: "\n")
    }

    func testTrainerOverviewShowsSharedContentOnly() throws {
        let app = try launch("trainer")
        let sam = element(app, "client.space-sam")
        XCTAssertTrue(sam.waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "client.space-riley").exists)
        // One button speaks the whole card.
        let samCard = app.buttons["client.open.space-sam"]
        XCTAssertTrue((samCard.value as? String ?? "").contains("check-in this week"), "\(samCard.value ?? "")")
        XCTAssertTrue((app.buttons["client.open.space-riley"].value as? String ?? "").contains("doesn’t share check-ins"))
        let code = element(app, "invite.code")
        reveal(app, code)
        XCTAssertEqual(code.label, "invite code j o r d a n 0 0 i n v i t e 0 1")
        let text = screenText(app) + cards(app)
        XCTAssertFalse(text.contains("Private: not shared"))
        XCTAssertFalse(text.contains("riley@client.test"))
        XCTAssertTrue(text.contains("1 note to answer"))
    }

    func testOnlyTheFailedRecipientStaysSelectedForAssignmentRetry() throws {
        let app = try launch("trainer", failRiley: true)
        let assign = app.buttons["clients.assign"]
        XCTAssertTrue(assign.waitForExistence(timeout: 10))
        assign.tap()
        let sam = app.switches["assign.client.space-sam"].firstMatch
        let riley = app.switches["assign.client.space-riley"].firstMatch
        for client in [sam, riley] {
            XCTAssertTrue(client.waitForExistence(timeout: 10))
            reveal(app, client)
            XCTAssertTrue(client.isHittable)
            // SwiftUI exposes the whole row as a switch. Tap the control at its trailing edge.
            client.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            XCTAssertEqual(client.value as? String, "1")
        }
        let send = app.buttons["assign.send"]
        XCTAssertTrue(send.isEnabled)
        send.tap()
        let close = app.buttons["assign.close"]
        XCTAssertTrue(close.wait(for: \.label, toEqual: "Done", timeout: 10))
        XCTAssertEqual(sam.value as? String, "0", "Sam has a copy already")
        XCTAssertEqual(riley.value as? String, "1", "Only Riley should be retried")
        XCTAssertTrue(send.isEnabled)
        send.tap()
        let empty = expectation(for: NSPredicate(format: "value == %@", "0"), evaluatedWith: riley)
        wait(for: [empty], timeout: 10)
        XCTAssertEqual(sam.value as? String, "0")
        XCTAssertFalse(send.isEnabled)
    }

    func testClientChecksInAndSeesItSaved() throws {
        let app = try launch("client")
        let open = element(app, "checkin.open")
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        XCTAssertEqual(open.label, "Edit check-in")
        open.tap()
        let five = app.buttons["checkin.sleep.5"]
        XCTAssertTrue(five.waitForExistence(timeout: 5))
        XCTAssertEqual(five.label, "sleep 5 of 5")
        five.tap()
        XCTAssertTrue(five.isSelected)
        app.buttons["checkin.save"].tap()
        let summary = element(app, "checkin.summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        XCTAssertTrue(summary.label.contains("sleep 5"), summary.label)
    }

    func testReplyTravelsFromTrainerToClient() throws {
        let app = try launch("trainerInClient")
        let field = app.textViews["note.reply.field"].exists ? app.textViews["note.reply.field"]
                                                             : app.textFields["note.reply.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        reveal(app, field)
        // In the margin of its box, above the text.
        field.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: -6)).tap()
        field.typeText("Drop the weight 5% next time")
        app.buttons["note.reply.send"].tap()
        XCTAssertTrue(app.staticTexts["waiting for your reply"].waitForNonExistence(timeout: 10))
        app.buttons["coaching.host.actAs"].tap()
        app.buttons["client"].tap()
        XCTAssertTrue(app.navigationBars["Coaching client"].waitForExistence(timeout: 10))
        let reply = element(app, "note.reply.text")
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(reply.label.contains("Drop the weight 5% next time"), reply.label)
    }

    func testTheCheckInLineBeingTypedStaysInView() throws { try checkIn(largest: false) }
    func testTheCheckInLineBeingTypedStaysInViewAtTheLargestText() throws { try checkIn(largest: true) }

    private func checkIn(largest: Bool) throws {
        let app = try launch("client", largest: largest)
        let open = element(app, "checkin.open")
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        reveal(app, open)
        open.tap()
        XCTAssertTrue(app.buttons["checkin.save"].waitForExistence(timeout: 5))
        app.typeLines(8, into: app.textFields["checkin.text"].firstMatch)
        keep(app, "check-in" + (largest ? ", largest" : ""))
        app.checkLineAboveDone(app.textFields["checkin.text"].firstMatch)
        app.buttons["checkin.save"].tap()
        XCTAssertTrue(app.buttons["checkin.save"].waitForNonExistence(timeout: 10))
    }

    func testLeavingAsksFirstWithTheWebWording() throws {
        let app = try launch("client")
        let leave = app.buttons["coaching.leave"]
        XCTAssertTrue(leave.waitForExistence(timeout: 10))
        reveal(app, leave)
        leave.tap()
        XCTAssertTrue(app.buttons["coaching.depart.confirm"].waitForExistence(timeout: 5))
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists && cancel.isHittable {
            cancel.tap()
        } else {
            // A popover-style confirmation uses a tap outside to cancel.
            app.navigationBars.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.buttons["coaching.depart.confirm"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, "coaching.shown").label.contains("avery@trainer.test"))
    }

    func testRevokingAShareShowsTheServersAnswer() throws {
        let app = try launch("client")
        let body = app.switches["sharing.body"]
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        reveal(app, body)
        XCTAssertEqual(body.value as? String, "shared")
        body.tap()
        let notice = element(app, "coaching.notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.label.contains("stopped sharing your body weight with avery@trainer.test"), notice.label)
        // The toggle shows the server's answer once it arrives.
        let revoked = expectation(for: NSPredicate(format: "value == %@", "not shared"), evaluatedWith: body)
        wait(for: [revoked], timeout: 10)
    }

    func testOfflineTrainerSeesCardsWithoutTraining() throws {
        let app = try launch("offline")
        let sam = app.buttons["client.open.space-sam"]
        XCTAssertTrue(sam.waitForExistence(timeout: 10))
        XCTAssertEqual(sam.value as? String, "Couldn’t load their training")
        // A client can't be opened offline. The reason shows and nothing moves.
        XCTAssertTrue(sam.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        reveal(app, sam)
        sam.tap()
        let alert = app.alerts["Couldn’t do that"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.staticTexts["you're offline. this needs a connection."].exists)
        alert.buttons["OK"].tap()
        XCTAssertEqual(element(app, "coaching.shown").label, "my programs")
        XCTAssertTrue(sam.waitForExistence(timeout: 10))
    }

    func testClientsSortByWhoHasBeenQuietLongest() throws {
        let app = try launch("trainer")
        // Riley has the most to look at. Casey hasn't trained at all.
        let riley = app.buttons["client.open.space-riley"], casey = app.buttons["client.open.space-casey"]
        XCTAssertTrue(casey.wait(for: \.isEnabled, toEqual: true, timeout: 12))
        for (order, first, second) in [("needs attention", riley, casey), ("quietest", casey, riley), ("name", casey, riley)] {
            app.buttons[order].tap()
            XCTAssertTrue(app.buttons[order].wait(for: \.isSelected, toEqual: true, timeout: 3), order)
            XCTAssertLessThan(first.frame.minY, second.frame.minY, order)
        }
    }

    /// Tapping a card is the switcher's switch, and lands on their Workout tab.
    func testAClientsCardOpensTheirWorkoutTab() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-checkOfflineLaunch", "-syntheticAccount", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US"]
        app.launch()
        func tap(_ id: String, line: UInt = #line) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10), id, line: line)
            reveal(app, button)
            XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 10), id, line: line)
            button.tap()
        }
        func type(_ text: String, into id: String, line: UInt = #line) {
            let field = app.textFields[id].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 6), id, line: line)
            field.tap()
            field.typeText(text)
        }
        tap("tab.account")
        tap("account.signIn")
        type("coach@example.invalid", into: "signIn.email")
        tap("signIn.send")
        XCTAssertTrue(app.staticTexts["signIn.sent"].waitForExistence(timeout: 6))
        type("000000", into: "signIn.code")
        tap("signIn.verify")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 10))
        let chip = app.buttons["workout.space"]
        func open(line: UInt = #line) {
            tap("tab.account", line: line)
            tap("account.coaching", line: line)
            tap("client.open.space-coach", line: line)
            XCTAssertTrue(chip.waitForExistence(timeout: 12), line: line)
            XCTAssertTrue(chip.wait(for: \.label, toEqual: "Showing Casey (client). Switch", timeout: 12), chip.label, line: line)
            XCTAssertTrue(app.buttons["tab.workout"].isSelected, line: line)
            XCTAssertTrue(app.staticTexts["Coach plan"].firstMatch.waitForExistence(timeout: 10), line: line)
            XCTAssertFalse(app.staticTexts["Own plan"].exists, line: line)
        }
        open()
        // Their weigh-ins are theirs to log.
        XCTAssertFalse(app.buttons["workout.logWeight"].exists)
        // The client already showing goes straight back to Workout.
        open()
    }

    func testLargeTextKeepsControlsReachable() throws {
        let app = try launch("client", large: true)
        for id in ["checkin.open", "sharing.checkIns", "coaching.leave"] {
            let target = element(app, id)
            XCTAssertTrue(target.waitForExistence(timeout: 10), id)
            reveal(app, target)
            XCTAssertTrue(target.isHittable, id)
            XCTAssertGreaterThanOrEqual(target.frame.height, 44 - 0.5, id)
        }
    }

    func testGateWithoutAScenarioIsNotTheDebugHost() throws {
        let app = XCUIApplication()
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-checkOfflineLaunch"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["home.title"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars["Coaching trainer"].exists)
    }

    // MARK: signed in

    private func launchSignedOut(_ app: XCUIApplication, _ extra: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        relaunch(app, extra)
    }

    private func relaunch(_ app: XCUIApplication, _ extra: [String]) {
        app.launchArguments = ["-checkOfflineLaunch", "-syntheticAccount", "-AppleLanguages", "(en)",
                               "-AppleLocale", "en_US"] + extra
        app.launch()
    }

    private func tap(_ app: XCUIApplication, _ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), id, line: line)
        reveal(app, button)
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 10), id, line: line)
        button.tap()
    }

    /// From the Account tab, as both@.
    private func signInToCoaching(_ app: XCUIApplication) {
        func type(_ text: String, into id: String) {
            let field = app.textFields[id].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 6), id)
            field.tap()
            field.typeText(text)
        }
        tap(app, "account.signIn")
        type("both@example.invalid", into: "signIn.email")
        tap(app, "signIn.send")
        XCTAssertTrue(app.staticTexts["signIn.sent"].waitForExistence(timeout: 6))
        type("000000", into: "signIn.code")
        tap(app, "signIn.verify")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 10))
        tap(app, "tab.account")
        tap(app, "account.coaching")
        XCTAssertTrue(app.staticTexts["coaching.shown"].waitForExistence(timeout: 12))
    }

    private func confirm(_ app: XCUIApplication, _ id: String) {
        tap(app, id)
        let yes = app.buttons["coaching.depart.confirm"].firstMatch
        XCTAssertTrue(yes.waitForExistence(timeout: 6))
        app.letAlertOpen()
        yes.tap()
    }

    func testSignedInClientLeavesAndTrainerDeletes() throws {
        let app = XCUIApplication()
        launchSignedOut(app)
        tap(app, "tab.account")
        signInToCoaching(app)
        let shown = app.staticTexts["coaching.shown"], notice = element(app, "coaching.notice")
        XCTAssertEqual(shown.label, "training with pat@example.invalid")
        XCTAssertTrue(element(app, "coaching.report").exists)
        keep(app, "leave-1-before")
        confirm(app, "coaching.leave")
        XCTAssertTrue(shown.wait(for: \.label, toEqual: "my programs", timeout: 15), shown.label)
        XCTAssertTrue(notice.waitForExistence(timeout: 6))
        XCTAssertTrue(notice.label.contains("you left pat@example.invalid"), notice.label)
        XCTAssertFalse(app.buttons["space.space-pat"].exists)
        keep(app, "leave-2-after")

        tap(app, "space.space-lee")
        XCTAssertTrue(shown.wait(for: \.label, toEqual: "Lee (client)", timeout: 12))
        confirm(app, "coaching.delete")
        XCTAssertTrue(shown.wait(for: \.label, toEqual: "my programs", timeout: 15), shown.label)
        XCTAssertTrue(notice.waitForExistence(timeout: 6))
        XCTAssertTrue(notice.label.contains("Lee's space was deleted"), notice.label)
        XCTAssertFalse(app.buttons["space.space-lee"].exists)
    }

    func testSignedInLeavingWaitsForItsAnswerAcrossARelaunch() throws {
        let app = XCUIApplication()
        launchSignedOut(app, ["-syntheticDeparture", "connection"])
        tap(app, "tab.account")
        signInToCoaching(app)
        confirm(app, "coaching.leave")
        let waiting = element(app, "gate.departure")
        XCTAssertTrue(waiting.waitForExistence(timeout: 15))
        XCTAssertTrue(waiting.label.contains("Leaving isn’t confirmed yet"), waiting.label)
        XCTAssertTrue(app.buttons["gate.retry"].exists)
        keep(app, "leave-3-waiting")

        app.terminate()
        relaunch(app, ["-syntheticServerOffline"])
        XCTAssertTrue(waiting.waitForExistence(timeout: 10), "still waiting after a relaunch")
        app.terminate()
        relaunch(app, ["-syntheticServerOnline"])
        let alert = app.alerts["You left your trainer"]
        XCTAssertTrue(alert.waitForExistence(timeout: 15))
        keep(app, "leave-4-answered")
        app.letAlertOpen()
        alert.buttons["OK"].tap()
        let chip = app.buttons["workout.space"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        XCTAssertEqual(chip.label, "Showing My programs. Switch")
    }

    func testSignedInLeavingRefusedOrOnAnOlderServer() throws {
        let app = XCUIApplication()
        launchSignedOut(app, ["-syntheticDeparture", "refusal"])
        tap(app, "tab.account")
        signInToCoaching(app)
        confirm(app, "coaching.leave")
        let alert = app.alerts["Couldn’t do that"]
        XCTAssertTrue(alert.waitForExistence(timeout: 15))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'nothing was done'")).firstMatch.exists)
        app.letAlertOpen()
        alert.buttons["OK"].tap()
        XCTAssertEqual(app.staticTexts["coaching.shown"].label, "training with pat@example.invalid")

        // Production until its schema is updated.
        app.terminate()
        relaunch(app, ["-syntheticOldServer"])
        tap(app, "tab.account")
        tap(app, "account.coaching")
        let web = element(app, "coaching.departures.web")
        XCTAssertTrue(web.waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["coaching.leave"].exists)
    }

    private func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Coaching over a signed-in synthetic account. both@ has a trainer,
    /// a client (Lee) and their own programs.
    func testSignedInCoachingFollowsTheAccount() throws {
        let app = XCUIApplication()
        launchSignedOut(app)
        tap(app, "tab.account")
        tap(app, "account.coaching")
        XCTAssertTrue(element(app, "coaching.gate").waitForExistence(timeout: 5), "signed out")
        XCTAssertTrue(app.staticTexts["Sign in to use coaching"].exists)
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2), "Nothing went wrong")
        app.backButton.tap()
        signInToCoaching(app)
        let shown = app.staticTexts["coaching.shown"]
        XCTAssertTrue(shown.waitForExistence(timeout: 12))
        XCTAssertEqual(shown.label, "training with pat@example.invalid")
        XCTAssertTrue(app.buttons["coaching.leave"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["coaching.delete"].exists)

        tap(app, "space.space-lee")
        XCTAssertTrue(shown.wait(for: \.label, toEqual: "Lee (client)", timeout: 12), "the switch stays on this screen")
        XCTAssertTrue(app.buttons["coaching.delete"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["coaching.leave"].exists)

        // Training moved with it.
        app.backButton.tap()
        tap(app, "tab.workout")
        let chip = app.buttons["workout.space"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        XCTAssertEqual(chip.label, "Showing Lee (client). Switch")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Lee plan'")).firstMatch
            .waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Pat plan'")).firstMatch.exists)
    }

    /// Without a provider, as in Release, the Account row opens the gate and
    /// this phone's data stays put.
    func testAccountRowOpensTheGate() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let tab = app.buttons["tab.account"]
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        tab.tap()
        let row = app.buttons["account.coaching"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        reveal(app, row)
        XCTAssertTrue(row.isHittable)
        XCTAssertEqual(row.label, "Open trainers and clients")
        XCTAssertGreaterThanOrEqual(row.frame.height, 44 - 0.5)
        row.tap()
        XCTAssertTrue(element(app, "coaching.gate").waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Trainers and clients"].exists)
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2), "Nothing went wrong")
        app.backButton.tap()
        XCTAssertTrue(app.buttons["account.backups"].waitForExistence(timeout: 5))
    }
}
