import XCTest

@MainActor
extension XCUIElement {
    /// Whether a tap can land, after giving a closing sheet or opening menu
    /// two seconds to finish. Swiping sooner can scroll the control away or
    /// close its menu.
    func settlesOnScreen() -> Bool {
        let screen = XCUIApplication().frame, deadline = Date.now.addingTimeInterval(2)
        repeat {
            // iOS 26.3 can fail the test when asked whether a lazy row below
            // the screen is hittable. A snapshot throws instead of failing.
            if exists, let frame = try? snapshot().frame, !frame.isEmpty, screen.intersects(frame), isHittable {
                return true
            }
            RunLoop.current.run(until: .now.addingTimeInterval(0.1))
        } while Date.now < deadline
        return false
    }

    /// Whether this is so far down that iOS 18 takes a tap on it for the home bar.
    var isUnderHomeBar: Bool { frame.midY > XCUIApplication().frame.maxY - 20 }

    /// Taps this field, or puts the cursor after its text. On iOS 18 a field in
    /// a form has the frame of its whole row. Its middle can be above the text,
    /// under a label, and its end is in the margin. A tap there does nothing.
    func focus(atEnd: Bool = false) {
        if #available(iOS 26, *) {
            guard atEnd else { return tap() }
            // A form's field takes taps up to 22 points around its text, partly beside its row.
            let around: CGFloat = frame.height < 60 ? 2 : 24
            return coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -around, dy: 0)).tap()
        }
        // The sheet with the field may still be sliding up.
        let deadline = Date.now.addingTimeInterval(2)
        var last = CGRect.null
        while frame != last, Date.now < deadline {
            last = frame
            RunLoop.current.run(until: .now.addingTimeInterval(0.1))
        }
        // Unlike tap(), a tap on a coordinate doesn't scroll to a field below the screen.
        for _ in 0..<4 where isUnderHomeBar { XCUIApplication().swipeUp(velocity: .slow) }
        let margin = frame.height < 44 ? 2.0 : 22
        coordinate(withNormalizedOffset: CGVector(dx: atEnd ? 1 : 0.5, dy: 0.65))
            .withOffset(CGVector(dx: atEnd ? -margin : 0, dy: 0)).tap()
    }

    /// The back button in this navigation bar, or in the app's. Before iOS 26 it
    /// has no identifier, only the title of the screen before.
    var backButton: XCUIElement {
        if #available(iOS 26, *) { return buttons["BackButton"].firstMatch }
        return (elementType == .navigationBar ? self : navigationBars.firstMatch).buttons.firstMatch
    }

    /// Checks what this field holds, once the app has had time to take in the
    /// last keys. On a slow Mac, typeText returns before that.
    func expectText(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date.now.addingTimeInterval(5)
        while value as? String != text, Date.now < deadline {
            RunLoop.current.run(until: .now.addingTimeInterval(0.1))
        }
        XCTAssertEqual(value as? String, text, file: file, line: line)
    }
}

@MainActor
extension XCUIElement {
    /// Scrolls with a finger that rests on this element first, and lifts while it still moves.
    func drag(by distance: CGFloat, after rest: TimeInterval = 0.05) {
        let middle = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: rest, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: distance)),
                     withVelocity: .default, thenHoldForDuration: 0)
    }
}

@MainActor
extension XCUIApplication {
    /// Call before a tap that can be on an alert. iOS 18 ignores taps until the
    /// alert has finished opening, about half a second.
    func letAlertOpen() {
        if #available(iOS 26, *) { return }
        if alerts.firstMatch.exists { RunLoop.current.run(until: .now.addingTimeInterval(0.6)) }
    }

    /// Picks a segment in a sheet that may still be opening. iOS 18 ignores taps
    /// until the sheet is open. XCTest doesn't wait for that there, as it does on
    /// iOS 26, so on a fast Mac the first tap can come too early.
    func pick(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let segment = buttons[label].firstMatch
        XCTAssertTrue(segment.exists || segment.waitForExistence(timeout: 6), label, file: file, line: line)
        XCTAssertTrue(segment.settlesOnScreen(), label, file: file, line: line)
        segment.tap()
        if #unavailable(iOS 26), !segment.wait(for: \.isSelected, toEqual: true, timeout: 1) { segment.tap() }
        XCTAssertTrue(segment.wait(for: \.isSelected, toEqual: true, timeout: 5), label, file: file, line: line)
    }

    /// Types lines at the end of a field that grows with them. iOS doesn't scroll for that.
    func typeLines(_ count: Int, into field: XCUIElement, line: UInt = #line) {
        for _ in 0..<20 where !field.exists || !field.isHittable || field.isUnderHomeBar { swipeUp() }
        XCTAssertTrue(field.isHittable, line: line)
        // What is behind the pinned Log set button or the tab bar counts as hittable too.
        for _ in 0..<4 where field.frame.midY > frame.height * 0.6 { swipeUp(velocity: .slow) }
        field.focus(atEnd: true)
        XCTAssertTrue(buttons["keyboard.done"].firstMatch.waitForExistence(timeout: 5), line: line)
        field.typeText((1...count).map { "\nLine \($0)" }.joined())
        let deadline = Date.now.addingTimeInterval(3)
        while field.frame.maxY > editingBottom(below: field), Date.now < deadline {
            RunLoop.current.run(until: .now.addingTimeInterval(0.1))
        }
    }

    /// The cursor is in the field's last line. The keyboard's own frame is no help here: XCTest
    /// leaves out its row of suggestions.
    func checkLineAboveDone(_ field: XCUIElement, line: UInt = #line) {
        XCTAssertLessThanOrEqual(field.frame.maxY, editingBottom(below: field), line: line)
    }

    /// Where the bars above the keyboard begin: Done, or a pinned Log set on top of it.
    private func editingBottom(below field: XCUIElement) -> CGFloat {
        let done = buttons["keyboard.done"].firstMatch.frame.minY, log = buttons["workout.log"].firstMatch
        guard log.exists, log.frame.minY > field.frame.minY else { return done }
        return min(done, log.frame.minY)
    }

    func expandWorkoutDay(_ name: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let previews = buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'workout.preview.'"))
        let day = name.map { previews.matching(NSPredicate(format: "label CONTAINS[c] %@", $0)).firstMatch }
            ?? previews.firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 6), "Missing day preview", file: file, line: line)
        if day.value as? String == "Collapsed" { day.tap() }
        XCTAssertEqual(day.value as? String, "Expanded", file: file, line: line)
    }
}
