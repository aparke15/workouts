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
    /// Scrolls with a finger that starts on this element and lifts while it still moves.
    func drag(by distance: CGFloat) {
        let middle = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: distance)),
                     withVelocity: .default, thenHoldForDuration: 0)
    }
}

@MainActor
extension XCUIApplication {
    func expandWorkoutDay(_ name: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let previews = buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'workout.preview.'"))
        let day = name.map { previews.matching(NSPredicate(format: "label CONTAINS[c] %@", $0)).firstMatch }
            ?? previews.firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 6), "Missing day preview", file: file, line: line)
        if day.value as? String == "Collapsed" { day.tap() }
        XCTAssertEqual(day.value as? String, "Expanded", file: file, line: line)
    }
}
