import XCTest
import UIKit

@MainActor
final class ControlsTests: XCTestCase {
    func testLoggerDetailsStayCollapsedAndSwapCancelPreservesDraft() {
        continueAfterFailure = false
        let fixture = ControlsFixture()
        fixture.open(.empty)
        let app = fixture.app
        XCTAssertTrue(app.staticTexts["workout.range"].exists)
        // Logger elements can appear before the exercise sheet finishes dismissing.
        XCTAssertTrue(app.buttons["Pause workout"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        fixture.enter("actual.weight", "37.5")
        fixture.tap("Done")
        fixture.tap("workout.swap")
        XCTAssertTrue(app.staticTexts["Swap for today"].waitForExistence(timeout: 5))
        fixture.enter("Replacement name", "New lift")
        fixture.tap("Cancel")
        XCTAssertEqual(app.textFields["actual.weight"].value as? String, "37.5")
        let order = app.buttons["workout.order"]
        for _ in 0..<3 where !order.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertEqual(order.value as? String, "Collapsed")
        XCTAssertFalse(app.staticTexts["Press \u{00B7} Set 2"].exists)
        order.tap()
        XCTAssertTrue(app.staticTexts["Press \u{00B7} Set 2"].waitForExistence(timeout: 5))
        order.tap()
        XCTAssertFalse(app.staticTexts["Press \u{00B7} Set 2"].exists)
        app.swipeDown()
        XCTAssertEqual(app.textFields["actual.weight"].value as? String, "37.5")
    }

    func testLoggerTargetsAndAlignment() throws {
        continueAfterFailure = false
        let fixture = ControlsFixture()
        fixture.open(.empty)
        let app = fixture.app
        let log = app.buttons["workout.log"]
        let skip = app.buttons["workout.skip"]
        XCTAssertEqual(log.label, "Log set")
        XCTAssertEqual(skip.label, "Skip set")
        XCTAssertEqual(log.frame.midY, skip.frame.midY, accuracy: 1)
        XCTAssertEqual(log.frame.width, skip.frame.width, accuracy: 1)
        var controls = [log, skip, app.buttons["workout.swap"], app.buttons["workout.setType"]]
        for id in ["actual.weight", "actual.reps"] {
            let field = app.textFields[id]
            let minus = app.buttons[id + ".decrease"]
            let plus = app.buttons[id + ".increase"]
            controls += [field, minus, plus, app.buttons[id + ".fill"]]
            XCTAssertEqual(field.frame.midX, (minus.frame.minX + plus.frame.maxX) / 2, accuracy: 1)
            XCTAssertEqual(field.frame.midY, plus.frame.midY, accuracy: 1)
        }
        for element in controls {
            XCTAssertGreaterThanOrEqual(element.frame.width, 44 - 0.5, element.identifier)
            XCTAssertGreaterThanOrEqual(element.frame.height, 44 - 0.5, element.identifier)
        }
        if !log.isHittable { app.swipeUp(velocity: .slow) }
        for button in [log, skip] {
            XCTAssertTrue(button.isHittable)
            try checkCenteredInk(button)
        }
    }

    // SwiftUI exposes a button as one element. Measure the painted label
    // rather than inferring its alignment from the button's outer frame.
    private func checkCenteredInk(_ button: XCUIElement) throws {
        let image = try XCTUnwrap(button.screenshot().image.cgImage)
        let width = image.width, height = image.height
        let scale = CGFloat(width) / button.frame.width
        let inset = Int(12 * scale)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let background = Int(pixels[(height / 2) * width + inset])
        var bounds = CGRect.null
        for y in inset..<(height - inset) {
            for x in inset..<(width - inset) where abs(Int(pixels[y * width + x]) - background) > 80 {
                bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        XCTAssertFalse(bounds.isNull, button.identifier)
        XCTAssertEqual(bounds.midX, CGFloat(width) / 2, accuracy: 3 * scale, button.identifier)
        XCTAssertEqual(bounds.midY, CGFloat(height) / 2, accuracy: 3 * scale, button.identifier)
    }

    func testFirstFocusReplacesThenTapMovesCaret() {
        continueAfterFailure = false
        let fixture = ControlsFixture()
        fixture.open(.empty)
        let weight = fixture.app.textFields["actual.weight"]
        fixture.tap("actual.weight.fill")
        XCTAssertEqual(weight.value as? String, "20")
        fixture.enter("actual.weight", "1234")
        weight.expectText("1234")
        // The numbers are centered. Tap between the two middle digits.
        weight.tap()
        weight.typeText(".")
        weight.expectText("12.34")
        fixture.tap("Done")
        fixture.enter("actual.weight", "42.5")
        weight.expectText("42.5")
        fixture.tap("Done")
        // The first tap selects the whole number again, even if nothing was typed the last time.
        weight.tap()
        fixture.tap("Done")
        fixture.enter("actual.weight", "9")
        weight.expectText("9")
        fixture.tap("Done")
        // The first key can leave the text as it was. The second one still goes after it.
        let reps = fixture.app.textFields["actual.reps"]
        fixture.enter("actual.reps", "1")
        reps.expectText("1")
        fixture.tap("Done")
        fixture.enter("actual.reps", "1")
        reps.typeText("2")
        reps.expectText("12")
        fixture.tap("Done")
        fixture.tap("actual.reps.fill")
        fixture.tap("actual.reps.decrease")
        XCTAssertEqual(fixture.app.textFields["actual.reps"].value as? String, "11")
        fixture.enter("actual.reps", "8")
        fixture.app.textFields["actual.reps"].expectText("8")
        fixture.tap("Done")
        fixture.tap("workout.log")
        if !fixture.app.staticTexts["1 of 3 sets logged"].exists { fixture.app.swipeDown() }
        XCTAssertTrue(fixture.app.staticTexts["1 of 3 sets logged"].waitForExistence(timeout: 5))
    }

    /// The old selection crashed the app on iOS 18 when the new number was shorter. In a longer
    /// one it kept the first digits selected, so typing replaced only those.
    func testButtonsPutTheCursorAfterTheNewNumber() {
        continueAfterFailure = false
        let fixture = ControlsFixture()
        fixture.open(.empty)
        let weight = fixture.app.textFields["actual.weight"]
        for (number, button, result) in [("10", "decrease", "5"), ("95", "increase", "100")] {
            fixture.enter("actual.weight", number)
            weight.expectText(number)
            fixture.tap("Done")
            weight.tap() // The first tap selects the whole number.
            fixture.tap("actual.weight.\(button)")
            weight.expectText(result)
            weight.typeText("1")
            weight.expectText(result + "1")
            fixture.tap("Done")
        }
        // Typing in the middle leaves the cursor there.
        fixture.enter("actual.weight", "1234")
        weight.expectText("1234")
        weight.tap()
        weight.typeText(".5")
        weight.expectText("12.534")
    }

    /// The field once drew itself again with the text from before each letter. Typed at this speed,
    /// about every second word lost letters.
    func testQuickTypingKeepsEveryLetter() {
        continueAfterFailure = false
        let fixture = ControlsFixture()
        fixture.open(.empty)
        // Logger elements can appear before the exercise sheet finishes dismissing.
        XCTAssertTrue(fixture.app.buttons["Pause workout"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        fixture.tap("workout.swap")
        let name = fixture.app.textFields["Replacement name"]
        for word in ["Winter", "Summer", "Spring", "Autumn", "Winter", "Summer", "Spring", "Autumn"] {
            fixture.enter("Replacement name", word)
            name.expectText(word)
            fixture.tap("Done")
        }
        // Typing and deleting before the end leaves the cursor there.
        fixture.enter("Replacement name", "Winter")
        name.expectText("Winter")
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.5)).tap()
        name.typeText("Coldx")
        name.typeText(XCUIKeyboardKey.delete.rawValue + " ")
        name.expectText("Cold Winter")
    }

    func testRepsOnlyFractionAndBlankSuggestion() {
        continueAfterFailure = false
        let fixture = ControlsFixture()
        fixture.open(.long)
        XCTAssertFalse(fixture.app.textFields["actual.weight"].exists)
        fixture.enter("actual.reps", "8.5")
        fixture.tap("Done")
        fixture.tap("actual.reps.increase")
        XCTAssertEqual(fixture.app.textFields["actual.reps"].value as? String, "9.5")
        fixture.enter("actual.reps", "4.1")
        fixture.tap("Done")
        fixture.tap("actual.reps.decrease")
        XCTAssertEqual(fixture.app.textFields["actual.reps"].value as? String, "3.1")
        fixture.tap("actual.reps.increase")
        XCTAssertEqual(fixture.app.textFields["actual.reps"].value as? String, "4.1")
        fixture.enter("actual.reps", XCUIKeyboardKey.delete.rawValue)
        fixture.tap("Done")
        fixture.tap("workout.log")
        let order = fixture.app.buttons["workout.order"]
        for _ in 0..<3 where !order.isHittable { fixture.app.swipeUp(velocity: .slow) }
        order.tap()
        let result = fixture.app.staticTexts["15 reps logged"].firstMatch
        if !result.waitForExistence(timeout: 3) { fixture.app.swipeUp() }
        XCTAssertTrue(result.waitForExistence(timeout: 5))
    }
}

extension ControlsTests {
    /// The system's bar above the keyboard is clear from iOS 26 on. It covered the reps while they
    /// were being edited, took the taps on the buttons beside them and lay on Log set.
    func testDoneLeavesTheEditedNumberAndLogSetAlone() {
        // On iOS 18 the bar is solid and has a place of its own.
        guard #available(iOS 26, *) else { return }
        continueAfterFailure = false
        let fixture = ControlsFixture(), app = fixture.app
        fixture.open(.empty)
        let done = app.buttons["Done"].firstMatch, log = app.buttons["workout.log"]
        let weight = app.textFields["actual.weight"], reps = app.textFields["actual.reps"]

        // Weight, reps, Log set: Done isn't needed in between, and the page stays where it is.
        edit(weight, to: "6", app, "default text")
        XCTAssertTrue(reps.isHittable)
        XCTAssertLessThanOrEqual(reps.frame.maxY, log.frame.minY)
        let place = reps.frame.minY
        edit(reps, to: "2", app, "default text")
        XCTAssertEqual(reps.frame.minY, place, accuracy: 1)
        log.tap()
        checkKeyboardLeft(app)
        let next = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Set 2'")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5), "Log set must log the set")
        if app.frame.height > 800 {
            XCTAssertEqual(log.frame.midY, app.buttons["workout.skip"].frame.midY, accuracy: 1, "Back in its row")
        }

        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
        app.launch()
        XCTAssertTrue(log.waitForExistence(timeout: 10))
        let bottom = log.frame
        for (field, sum) in [(weight, "6"), (reps, "2")] {
            // What is behind the pinned button counts as hittable too.
            for _ in 0..<6 where !field.settlesOnScreen() || field.frame.maxY > log.frame.minY { app.swipeUp(velocity: .slow) }
            edit(field, to: sum, app, "large text")
            if field === weight {
                done.tap()
            } else {
                let label = app.staticTexts["Reps"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                label.press(forDuration: 0, thenDragTo: label.withOffset(CGVector(dx: 0, dy: 80)))
            }
            checkKeyboardLeft(app)
            XCTAssertTrue(log.wait(for: \.frame, toEqual: bottom, timeout: 2), "Log set must be back at the bottom")
        }
    }

    /// A note grows with its text. iOS doesn't scroll for that, so the line being typed went behind Done.
    func testDoneLeavesTheLineOfANoteBeingTypedAlone() {
        continueAfterFailure = false
        let fixture = ControlsFixture(), app = fixture.app
        fixture.open(.empty)
        // At this size the note is taller than what the keyboard leaves of the page.
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let options = app.buttons["Workout options"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        for _ in 0..<6 where !options.settlesOnScreen() { app.swipeUp(velocity: .slow) }
        options.tap()
        fixture.tap("Workout note")
        let empty = app.textFields["Workout note"].firstMatch, done = app.buttons["keyboard.done"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 5))
        empty.focus()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        // Its name is its placeholder, which goes with the first letter.
        let note = app.textFields.matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
        let cancel = app.buttons["Cancel"].firstMatch

        // One line that wraps, then lines of their own. The cursor is in the last one.
        var text = "Keep both elbows close to the body"
        note.typeText(text)
        note.expectText(text)
        settle { note.frame.maxY <= done.frame.minY }
        capture("note-wrapped")
        XCTAssertLessThanOrEqual(note.frame.maxY, done.frame.minY, "wrapped")
        note.typeText("\nTwo\nThree\nFour\nFive")
        text += "\nTwo\nThree\nFour\nFive"
        note.expectText(text)
        settle { note.frame.maxY <= done.frame.minY }
        capture("note-typed")
        XCTAssertLessThanOrEqual(note.frame.maxY, done.frame.minY, "typed")
        XCTAssertLessThan(note.frame.minY, cancel.frame.maxY, "The note must be too tall to fit, or this checks nothing")

        // Hold the space bar and drag, to move the cursor up to the first line. Typing there keeps it in view.
        let space = app.keyboards.keys["space"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        space.press(forDuration: 1, thenDragTo: space.withOffset(CGVector(dx: 0, dy: -600)),
                    withVelocity: .slow, thenHoldForDuration: 1)
        for step in ["moved", "edited"] {
            if step == "edited" {
                note.typeText("x")
                XCTAssertFalse((note.value as? String ?? "").hasSuffix("x"), "The cursor must have left the last line")
            }
            settle { note.frame.minY >= cancel.frame.maxY }
            capture("note-first-line-\(step)")
            XCTAssertGreaterThanOrEqual(note.frame.minY, cancel.frame.maxY, "first line, \(step)")
            XCTAssertLessThan(note.frame.minY, done.frame.minY, "first line, \(step)")
        }
    }

    private func settle(_ done: () -> Bool) {
        let deadline = Date.now.addingTimeInterval(3)
        while !done(), Date.now < deadline { RunLoop.current.run(until: .now.addingTimeInterval(0.1)) }
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIApplication().screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Taps a number of the set, types 1 and adds a step. Each time, from the bottom up, Done, Log set and
    /// the number with its buttons must be in full view and take taps.
    private func edit(_ field: XCUIElement, to sum: String, _ app: XCUIApplication, _ size: String) {
        let id = field.identifier, more = app.buttons["\(id).increase"], log = app.buttons["workout.log"]
        let done = app.buttons["Done"].firstMatch
        for typed in ["", "1"] {
            if typed.isEmpty { field.tap() } else { field.typeText(typed) }
            let step = "\(id) \(typed.isEmpty ? "tapped" : "typed"), \(size)"
            XCTAssertTrue(done.waitForExistence(timeout: 5), step)
            // The page may still be moving up.
            XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 4), step)
            var bottom = done.frame.minY
            for control in [log, field, app.buttons["\(id).decrease"], more] {
                XCTAssertTrue(control.isHittable, "\(control) \(step)")
                XCTAssertLessThanOrEqual(control.frame.maxY, bottom, "\(control) \(step)")
                if control === log { bottom = log.frame.minY }
            }
        }
        more.tap()
        field.expectText(sum)
    }

    private func checkKeyboardLeft(_ app: XCUIApplication, line: UInt = #line) {
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), line: line)
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForNonExistence(timeout: 2), "Done stays without the keyboard", line: line)
    }

    func testLargeLoggerKeepsTitleAndActionsSeparate() {
        continueAfterFailure = false
        let fixture = ControlsFixture()
        let app = fixture.app
        app.launchEnvironment["CONTROLS_SIZE"] = "large"
        fixture.open(.long)
        let progress = app.staticTexts["0 of 3 sets logged"]
        // Logger elements can appear before the exercise sheet finishes dismissing.
        XCTAssertTrue(progress.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.buttons["Pause workout"].isHittable)
        let title = app.staticTexts["Slow tempo glute bridge with controlled lowering and overhead reach"]
        let range = app.staticTexts["workout.range"]
        let type = app.buttons["workout.setType"]
        let swap = app.buttons["workout.swap"]
        XCTAssertGreaterThan(title.frame.height, 70)
        XCTAssertGreaterThan(title.frame.width, app.frame.width * 0.7)
        XCTAssertTrue(range.label.contains("8-15"))
        for item in [type, swap] {
            XCTAssertGreaterThanOrEqual(item.frame.height, 44 - 1e-9)
            XCTAssertGreaterThanOrEqual(item.frame.width, 44 - 1e-9)
            XCTAssertLessThanOrEqual(title.frame.maxY, item.frame.minY)
            XCTAssertFalse(range.frame.intersects(item.frame))
        }
        XCTAssertFalse(type.frame.intersects(swap.frame))
        // On the 390pt simulator even the four-line title leaves both actions
        // above the home indicator at the first accessibility category.
        if app.frame.width == 390 && app.frame.height == 844 {
            for action in [app.buttons["workout.log"], app.buttons["workout.skip"]] {
                XCTAssertTrue(action.isHittable)
                XCTAssertLessThanOrEqual(action.frame.maxY, app.frame.maxY - 34)
            }
        }
        if !swap.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(type.isHittable)
        XCTAssertTrue(swap.isHittable)
        swap.tap()
        XCTAssertTrue(app.textFields["Replacement name"].waitForExistence(timeout: 5))
        fixture.tap("Cancel")
        XCTAssertTrue(app.buttons["workout.swap"].waitForExistence(timeout: 5))
    }
}
