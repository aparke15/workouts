import XCTest

@MainActor
final class NavigationTests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(largeText: Bool = false) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["WORKOUT_TEST_NOW"] = "1800000000000"
        app.launchEnvironment["WORKOUT_TEST_ZONE"] = "America/New_York"
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
        }
        app.launch()
        XCTAssertTrue(app.buttons["tab.workout"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["home.title"].value as? String, "Network guard active")
    }

    private func select(_ name: String) {
        let button = app.buttons["tab." + name]
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(button.label, name.capitalized)
        XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        XCTAssertGreaterThanOrEqual(button.frame.width, 44)
        button.tap()
        XCTAssertTrue(button.wait(for: \.isSelected, toEqual: true, timeout: 3))
        for other in ["workout", "calendar", "progress", "account"] where other != name {
            XCTAssertFalse(app.buttons["tab." + other].isSelected)
        }
    }

    func testEmptyHomeAndAccountSettings() {
        launch()
        XCTAssertFalse(app.textFields["Program name"].exists)
        XCTAssertTrue(app.buttons["workout.oneOff"].isHittable)
        XCTAssertTrue(app.buttons["workout.newProgram"].isHittable)
        XCTAssertEqual(app.buttons.matching(identifier: "workout.oneOff").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "workout.newProgram").count, 1)
        XCTAssertFalse(app.buttons["workout.files"].exists)
        select("account")
        XCTAssertTrue(app.buttons["workout.files"].isHittable)
        XCTAssertTrue(app.buttons["account.plates"].isHittable)
        select("workout")
        app.buttons["workout.newProgram"].tap()
        let name = app.textFields["Program name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Evening")
        app.buttons["Done"].firstMatch.tap()
        app.buttons["Back"].tap()
        XCTAssertFalse(name.exists)
        app.buttons["workout.newProgram"].tap()
        XCTAssertEqual(name.value as? String, "Evening")
    }

    func testWorkoutDraftAndCalendarSelectionSurviveTabChanges() {
        launch()
        app.buttons["workout.newProgram"].tap()
        let field = app.textFields["Program name"]
        field.tap()
        field.typeText("Winter")
        select("calendar")
        XCTAssertFalse(field.exists)
        let day = app.buttons["calendar.2027-1-2"]
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        XCTAssertTrue(day.isSelected)
        select("progress")
        XCTAssertFalse(day.exists)
        XCTAssertTrue(app.staticTexts["progress.empty"].waitForExistence(timeout: 5))
        select("account")
        XCTAssertFalse(app.staticTexts["progress.empty"].exists)
        app.buttons["account.backups"].tap()
        XCTAssertTrue(app.buttons["Restore from Files"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["tab.account"].isSelected)
        select("calendar")
        XCTAssertTrue(day.isSelected)
        select("workout")
        XCTAssertEqual(field.value as? String, "Winter")
        app.buttons["Next: edit program"].tap()
        XCTAssertTrue(app.buttons["Create program"].waitForExistence(timeout: 5))
        checkExclusiveScreen()
        app.buttons["Leave draft"].tap()
        let resume = app.buttons["Continue Winter"]
        XCTAssertTrue(resume.wait(for: \.isHittable, toEqual: true, timeout: 5))
        // XCTest can report a 44 pt frame as 43.99999999999997 after scrolling.
        let minimum = CGFloat(44) - 1e-9
        XCTAssertGreaterThanOrEqual(resume.frame.height, minimum)
        XCTAssertGreaterThanOrEqual(resume.frame.width, minimum)
        resume.tap()
        XCTAssertTrue(app.buttons["Create program"].waitForExistence(timeout: 5))
        checkExclusiveScreen()
    }

    func testLargeTextDraftFieldsStayVisibleWhileTyping() {
        launch(largeText: true)
        app.buttons["workout.newProgram"].tap()
        let title = app.descendants(matching: .any)["home.title"]
        let tabs = app.buttons["tab.calendar"]
        let keyboard = app.keyboards.firstMatch
        // A single line of title text is about 34 pt tall at default size and 46 pt at Accessibility 1.
        let heading = app.staticTexts["New program"]
        XCTAssertGreaterThan(heading.frame.height, 40)
        let form = app.scrollViews.containing(.textField, identifier: "draft.weeks").firstMatch
        func check(_ field: XCUIElement) {
            XCTAssertTrue(field.isHittable)
            XCTAssertGreaterThanOrEqual(field.frame.minY, title.frame.maxY)
            XCTAssertGreaterThanOrEqual(field.frame.minY, form.frame.minY)
            XCTAssertLessThanOrEqual(field.frame.maxY, min(tabs.frame.minY, keyboard.frame.minY))
            XCTAssertTrue(app.buttons["tab.workout"].isSelected)
        }
        func edit(_ field: XCUIElement, text: String, trailing: Bool = false) {
            for _ in 0..<3 where !field.isHittable { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(field.isHittable)
            if trailing {
                // Weeks is trailing-aligned. A center tap puts the cursor before the old digit.
                field.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                    .withOffset(CGVector(dx: -13, dy: 0)).tap()
            } else {
                field.tap()
            }
            XCTAssertTrue(keyboard.waitForExistence(timeout: 4))
            check(field)
            field.typeText(text)
            check(field)
        }
        let name = app.textFields["Program name"]
        edit(name, text: "Winter")
        XCTAssertEqual(name.value as? String, "Winter")
        let weeks = app.textFields["draft.weeks"]
        XCTAssertEqual(weeks.value as? String, "6")
        edit(weeks, text: XCUIKeyboardKey.delete.rawValue + "4", trailing: true)
        XCTAssertEqual(weeks.value as? String, "4")
        XCTAssertEqual(name.value as? String, "Winter")
    }

    func testNewProgramTypeAndNameWithKeyboard() {
        launch()
        app.buttons["workout.newProgram"].tap()
        app.buttons["program.type"].tap()
        app.buttons["Cardio"].tap()
        let name = app.textFields["Program name"]
        name.tap()
        name.typeText("Ride")
        let next = app.buttons["Next: edit program"]
        let keyboard = app.keyboards.firstMatch
        let calendar = app.buttons["tab.calendar"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 4))
        // A partly clipped button can still be hittable even when its center hits Calendar.
        XCTAssertTrue(name.isHittable)
        XCTAssertTrue(next.isHittable)
        XCTAssertLessThanOrEqual(next.frame.maxY, calendar.frame.minY)
        XCTAssertLessThanOrEqual(next.frame.maxY, keyboard.frame.minY)
        next.tap()
        XCTAssertTrue(app.staticTexts["New cardio program · Not created yet"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Ride"].exists)
    }

    func testTimersAndWorkoutExcludeTabAndBackupActions() {
        launch()
        app.buttons["workout.timers"].tap()
        XCTAssertTrue(app.buttons["timers.back"].waitForExistence(timeout: 5))
        checkExclusiveScreen()
        app.buttons["timers.back"].tap()
        select("workout")
        app.buttons["workout.oneOff"].tap()
        XCTAssertTrue(app.buttons["Start blank workout"].waitForExistence(timeout: 5))
        app.buttons["Start blank workout"].tap()
        XCTAssertTrue(app.buttons["Add exercise for today"].waitForExistence(timeout: 5))
        checkExclusiveScreen()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Add exercise for today"].waitForExistence(timeout: 8))
        checkExclusiveScreen()
    }

    private func checkExclusiveScreen() {
        for id in ["tab.workout", "tab.progress", "tab.calendar", "tab.account",
                   "account.backups", "home.backups", "workout.programs"] {
            XCTAssertFalse(app.buttons[id].exists, id)
        }
    }
}
