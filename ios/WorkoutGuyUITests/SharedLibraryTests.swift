import XCTest

/// The shared exercise library and "Done before" names in the add-exercise form.
/// Signed in, it talks to the Debug-only synthetic server, which has two
/// approved exercises with `-syntheticLibrary`. Synthetic names only.
@MainActor
final class SharedLibraryTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
    }

    private func launch(_ flags: [String] = []) {
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func see(_ element: XCUIElement, timeout: TimeInterval = 8, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), element.description, line: line)
    }

    /// Scrolls the form down until the element is on screen. Rows are created lazily.
    private func reveal(_ element: XCUIElement, line: UInt = #line) {
        for _ in 0..<8 where !element.settlesOnScreen() || element.isUnderHomeBar { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable, element.description, line: line)
    }

    private func tap(_ id: String, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        see(button, line: line)
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 6), id, line: line)
        button.tap()
    }

    private func type(_ text: String, into id: String, line: UInt = #line) {
        let field = app.textFields[id].firstMatch
        see(field, line: line)
        field.focus()
        field.typeText(text)
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func signIn() {
        tap("tab.account")
        tap("account.signIn")
        type("a@example.invalid", into: "signIn.email")
        tap("signIn.send")
        see(app.staticTexts["signIn.sent"])
        type("000000", into: "signIn.code")
        tap("signIn.verify")
        XCTAssertTrue(app.otherElements["signIn.sheet"].waitForNonExistence(timeout: 10))
        tap("tab.workout")
    }

    private func addToProgramA() {
        app.expandWorkoutDay()
        let add = app.buttons["Add exercise to A"].firstMatch
        see(add, timeout: 15)
        reveal(add)
        add.tap()
        see(app.textFields["Exercise name"])
    }

    func testSharedExercisesAndSuggestingYourOwn() {
        launch(["-syntheticAccount", "-syntheticLibrary"])
        signIn()

        // Someone else's approved exercise: found by part of its name, with muscles and a how-to.
        // It is in the library already, so there is nothing to share.
        addToProgramA()
        type("Synthetic corner", into: "Exercise name")
        see(app.buttons["Synthetic corner twist"], timeout: 12)
        capture("shared-search")
        tap("Synthetic corner twist")
        see(app.staticTexts["Works obliques, abs · barbell"])
        XCTAssertFalse(any("library.pending").exists)
        tap("Done")
        tap("guide.library")
        see(app.staticTexts["guide.name"])
        XCTAssertEqual(app.staticTexts["guide.name"].label, "Synthetic corner twist")
        XCTAssertTrue(app.staticTexts["guide.setup"].exists)
        XCTAssertFalse(app.buttons["guide.search"].exists, "a shared name is never put in a web search")
        capture("shared-guide")
        tap("guide.done")
        for _ in 0..<5 where !app.buttons["Save exercise"].settlesOnScreen() { app.swipeUp(velocity: .slow) }
        XCTAssertFalse(any("share.toggle").exists)
        tap("Cancel")

        // A new name: sharing starts on, and can carry muscles, equipment and a how-to.
        addToProgramA()
        type("Synthetic hip loop", into: "Exercise name")
        tap("Done")
        type("20", into: "Starting weight")
        tap("Done")
        let toggle = app.switches["share.toggle"].firstMatch
        reveal(toggle)
        XCTAssertEqual(toggle.value as? String, "1")
        for id in ["share.muscle.glutes", "share.muscle.hamstrings", "share.equipment.barbell"] {
            reveal(app.buttons[id].firstMatch)
            tap(id)
            XCTAssertTrue(app.buttons[id].firstMatch.isSelected, id)
        }
        capture("share-form")
        reveal(app.buttons["share.howTo"].firstMatch)
        tap("share.howTo")
        let steps = any("share.howTo.steps")
        reveal(steps)
        steps.focus()
        steps.typeText("See www.example.invalid")
        steps.expectText("See www.example.invalid")
        tap("Done")
        let problem = any("share.howTo.problem")
        reveal(problem)
        XCTAssertTrue(problem.label.hasPrefix("Leave out links."), problem.label)
        let typed = (steps.value as? String ?? "").count
        for _ in 0..<4 where !steps.settlesOnScreen() { app.swipeDown(velocity: .slow) }
        steps.focus(atEnd: true)
        steps.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: typed) + "Draw a slow loop with the hips")
        XCTAssertTrue(problem.waitForNonExistence(timeout: 4))
        if app.buttons["Done"].exists { tap("Done") }
        reveal(app.buttons["Save exercise"].firstMatch)
        tap("Save exercise")
        see(app.staticTexts["Synthetic hip loop"])

        // Its author sees it straight away, marked as waiting, and still does after a relaunch.
        checkWaiting()
        capture("share-waiting")
        tap("Cancel")
        app.terminate()
        launch(["-syntheticAccount"])
        checkWaiting()
        tap("Cancel")
    }

    /// The how-to fields take several lines, and grow with them. The bar with Done ends above the
    /// keyboard, and the line being typed has to stay above that bar.
    func testDoneNeverCoversTheHowToFieldBeingEdited() {
        launch(["-syntheticAccount", "-syntheticLibrary"])
        signIn()
        addToProgramA()
        type("Synthetic hip loop", into: "Exercise name")
        tap("Done")
        reveal(app.buttons["share.howTo"].firstMatch)
        tap("share.howTo")
        let done = app.buttons["keyboard.done"].firstMatch
        for section in ["setup", "steps", "cues", "mistakes"] {
            let field = any("share.howTo.\(section)")
            reveal(field)
            field.focus()
            see(done)
            capture("how-to-\(section)-opened")
            expect(field, above: done, "\(section) when opened")
            field.typeText("One\nTwo\nThree\nFour")
            field.expectText("One\nTwo\nThree\nFour")
            capture("how-to-\(section)-typed")
            expect(field, above: done, "\(section) with four lines")
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 4))
        }
        tap("Cancel")
    }

    /// Gives the page a moment to scroll.
    private func expect(_ field: XCUIElement, above bar: XCUIElement, _ message: String, line: UInt = #line) {
        let deadline = Date.now.addingTimeInterval(3)
        while field.frame.maxY > bar.frame.minY, Date.now < deadline {
            RunLoop.current.run(until: .now.addingTimeInterval(0.1))
        }
        XCTAssertLessThanOrEqual(field.frame.maxY, bar.frame.minY, message, line: line)
    }

    func testReportingIsOfferedOnlyOnWhatOthersShared() {
        launch(["-syntheticAccount", "-syntheticLibrary"])
        signIn()
        let report = any("library.report")

        // With a how-to, the link is at its end.
        addToProgramA()
        type("Synthetic corner", into: "Exercise name")
        see(app.buttons["Synthetic corner twist"], timeout: 12)
        tap("Synthetic corner twist")
        tap("Done")
        tap("guide.library")
        see(app.staticTexts["guide.name"])
        reveal(report)
        capture("report-guide")
        tap("guide.done")
        tap("Cancel")

        // Without one, it is where the exercise is described.
        addToProgramA()
        type("Synthetic sled row", into: "Exercise name")
        see(report)
        capture("report-form")
        tap("Cancel")

        // A built-in exercise was written by us.
        addToProgramA()
        type("Bench press", into: "Exercise name")
        tap("Done")
        tap("guide.library")
        see(app.staticTexts["guide.name"])
        reveal(app.staticTexts["guide.notice"])
        XCTAssertFalse(report.exists)
        tap("guide.done")
        tap("Cancel")
    }

    private func checkWaiting() {
        addToProgramA()
        type("Synthetic hip loop", into: "Exercise name")
        see(any("library.pending"), timeout: 12)
        see(app.staticTexts["Works glutes, hamstrings · barbell"])
        XCTAssertFalse(any("share.toggle").exists)
    }

    func testDoneBeforeNamesWorkSignedOutAndNothingIsOfferedForSharing() {
        launch()
        tap("workout.oneOff")
        tap("Start blank workout")
        tap("Add exercise for today")
        type("Zorb press", into: "Exercise name")
        type("20", into: "Starting weight")
        tap("Done")
        reveal(app.buttons["Save exercise"].firstMatch)
        XCTAssertFalse(any("share.toggle").exists, "sharing needs an account")
        tap("Save exercise")
        type("8", into: "actual.reps")
        tap("Done")
        reveal(app.buttons["workout.log"].firstMatch)
        tap("workout.log")

        // Another metric is chosen first: the name brings back how it was logged.
        // With a set in it, the workout adds exercises from the menu at the top.
        let options = app.buttons["Workout options"].firstMatch
        for _ in 0..<6 where !options.settlesOnScreen() { app.swipeDown(velocity: .slow) }
        tap("Workout options")
        tap("Add exercise for today")
        app.pick("Reps only")
        type("zor", into: "Exercise name")
        see(app.staticTexts["Done before"])
        capture("done-before")
        tap("Zorb press")
        app.textFields["Exercise name"].expectText("Zorb press")
        see(app.textFields["Starting weight"])
        see(any("doneBefore.note"))
    }
}
