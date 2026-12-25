import XCTest

@MainActor
extension XCUIElement {
    /// Whether a tap can land, after giving a closing sheet or opening menu
    /// two seconds to finish. Swiping sooner can scroll the control away or
    /// close its menu.
    func settlesOnScreen() -> Bool {
        (exists && isHittable) || wait(for: \.isHittable, toEqual: true, timeout: 2)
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
