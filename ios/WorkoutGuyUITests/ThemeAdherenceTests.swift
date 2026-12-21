import XCTest

/// Final UI polish (#123): the chosen theme reaches open sheets, the app
/// behind them and the next launch, and boundary custom palettes are painted
/// with readable pairs. The app reports its painted colors through a Debug
/// probe (-themeProbe). Expected values are the answers of the desktop
/// replay in ios/scripts/theme-presentation.test.ts. Synthetic data only.
@MainActor
final class ThemeAdherenceTests: XCTestCase {
    private let app = XCUIApplication()
    private let id = UUID().uuidString

    private let midnight = "base #000000 panel #171717 ink #fafafa dim #a3a3a3 accent #a3e635 error #f87171 accentText #a3e635 switch #a3e635 system #fafafa prompt #a3a3a3"
    private let plum = "base #150c1d panel #22192a ink #f4ecfb dim #a8a0b0 accent #f0abfc error #fca5a5 accentText #f0abfc switch #f0abfc system #f4ecfb prompt #a8a0b0"

    private func launch(_ flags: [String] = []) {
        continueAfterFailure = false
        app.launchEnvironment["WORKOUT_TEST_ID"] = id
        app.launchArguments = ["-checkOfflineLaunch", "-themeProbe", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + flags
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
    }

    private func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

    private func reveal(_ control: XCUIElement, line: UInt = #line) {
        if control.exists && control.isHittable { return }
        if control.wait(for: \.isHittable, toEqual: true, timeout: 2) { return }
        for _ in 0..<8 where !control.exists || !control.isHittable { app.swipeUp(velocity: .slow) }
        for _ in 0..<8 where !control.exists || !control.isHittable { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(control.isHittable, control.description, line: line)
    }

    private func tap(_ id: String, line: UInt = #line) {
        let control = button(id)
        reveal(control, line: line)
        XCTAssertTrue(control.isEnabled || control.wait(for: \.isEnabled, toEqual: true, timeout: 4), id, line: line)
        control.tap()
    }

    /// Waits until the probe reports exactly these colors.
    private func painted(_ probe: String, _ colors: String, line: UInt = #line) {
        let element = app.descendants(matching: .any).matching(identifier: probe).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 6), probe, line: line)
        let expected = NSPredicate(format: "value == %@", colors)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: expected, evaluatedWith: element)], timeout: 6), .completed,
                       "\(probe): \(element.value as? String ?? "no value")", line: line)
    }

    // The sheet stays open while a theme saves. Its probe may still be reporting
    // the previous palette, including when switching between two custom themes.
    private func paintedValue(_ probe: String, bases: [String], line: UInt = #line) -> [String: String] {
        let element = app.descendants(matching: .any).matching(identifier: probe).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 6), probe, line: line)
        let painted = NSCompoundPredicate(orPredicateWithSubpredicates: bases.map {
            NSPredicate(format: "value BEGINSWITH %@", "base \($0) ")
        })
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: painted, evaluatedWith: element)], timeout: 6),
                       .completed, "\(probe): expected a base in \(bases)", line: line)
        let words = (element.value as? String ?? "").split(separator: " ").map(String.init)
        var colors: [String: String] = [:]
        for index in stride(from: 0, to: words.count - 1, by: 2) { colors[words[index]] = words[index + 1] }
        return colors
    }

    private func openThemes() {
        tap("tab.account")
        tap("account.theme")
        XCTAssertTrue(button("theme.done").waitForExistence(timeout: 5))
    }

    private func replaceHex(_ key: String, with value: String) {
        let field = app.textFields["theme.custom.\(key).hex"].firstMatch
        reveal(field)
        let old = field.value as? String ?? ""
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + value)
        XCTAssertEqual(field.value as? String, value)
    }

    private func useCustom(base: String, ink: String, accent: String, line: UInt = #line) {
        tap("theme.custom.edit", line: line)
        XCTAssertTrue(app.textFields["theme.custom.base.hex"].waitForExistence(timeout: 5), line: line)
        replaceHex("base", with: base)
        replaceHex("ink", with: ink)
        // The keyboard can cover Accent and intercept the swipe to reveal it.
        tap("Done", line: line)
        replaceHex("accent", with: accent)
        tap("Done", line: line)
        let check = app.staticTexts["theme.custom.check"].firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 4), line: line)
        let readable = NSPredicate(format: "label BEGINSWITH %@", "Readable:")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: readable, evaluatedWith: check)], timeout: 4), .completed,
                       check.label, line: line)
        tap("theme.custom.use", line: line)
        XCTAssertTrue(button("theme.option.custom").wait(for: \.isSelected, toEqual: true, timeout: 5), line: line)
    }

    func testThemeRepaintsAnOpenSheetTheAppBehindItAndTheNextLaunch() {
        launch()
        painted("theme.probe.app", midnight)
        openThemes()
        painted("theme.probe.sheet", midnight)

        // A pick repaints the sheet that is open.
        tap("theme.option.plum")
        painted("theme.probe.sheet", plum)

        // A light preset: the accent keeps its color as a fill and is
        // strengthened only as normal-sized text.
        tap("theme.scheme.light")
        tap("theme.option.wheat")
        let wheat = paintedValue("theme.probe.sheet", bases: ["#f2e5bc"])
        XCTAssertEqual([wheat["base"], wheat["panel"], wheat["ink"], wheat["accent"]],
                       ["#f2e5bc", "#ebdbb2", "#3c3836", "#79740e"])
        XCTAssertNotEqual(wheat["accentText"], wheat["accent"])
        XCTAssertEqual(wheat["switch"], wheat["accent"])

        // System follows the phone. It is one of the two default themes.
        tap("theme.option.system")
        let system = paintedValue("theme.probe.sheet", bases: ["#000000", "#ffffff"])
        XCTAssertTrue(["#000000", "#ffffff"].contains(system["base"] ?? ""), "\(system)")

        tap("theme.scheme.dark")
        tap("theme.option.plum")
        painted("theme.probe.sheet", plum)
        tap("theme.done")
        XCTAssertTrue(button("theme.done").waitForNonExistence(timeout: 5))
        painted("theme.probe.app", plum)

        // Another sheet opened from the themed app is painted the same way.
        tap("account.backups")
        painted("theme.probe.surface", plum)
        app.terminate()

        // The next launch paints the saved theme, then reset returns to the default.
        launch()
        painted("theme.probe.app", plum)
        openThemes()
        painted("theme.probe.sheet", plum)
        tap("theme.reset")
        painted("theme.probe.sheet", midnight)
        tap("theme.done")
        XCTAssertTrue(button("theme.done").waitForNonExistence(timeout: 5))
        painted("theme.probe.app", midnight)
    }

    func testBoundaryCustomPalettesArePaintedWithReadablePairs() {
        launch()
        openThemes()

        // Text at the 4.5:1 floor: cards go flat so text on them still reads.
        useCustom(base: "#ffffff", ink: "#767676", accent: "#949494")
        let floor = paintedValue("theme.probe.sheet", bases: ["#ffffff"])
        XCTAssertEqual([floor["base"], floor["panel"], floor["ink"], floor["dim"]],
                       ["#ffffff", "#ffffff", "#767676", "#767676"])
        XCTAssertEqual(floor["accentText"], "#767676")

        // Two hues: secondary text is checked on the page as well as on cards.
        useCustom(base: "#c00d4f", ink: "#0cfece", accent: "#ffffff")
        let hues = paintedValue("theme.probe.sheet", bases: ["#c00d4f"])
        XCTAssertEqual([hues["panel"], hues["dim"], hues["error"], hues["switch"]],
                       ["#b51b57", "#10f9cc", "#0cfece", "#cccccc"])

        // A mid-tone page with black text counts as dark, so rounded text
        // fields, the keyboard bar and alerts are the system's dark grey.
        // Their text and caret turn white. The error red fails on this
        // page, so errors use the text color and rely on their words.
        useCustom(base: "#777777", ink: "#000000", accent: "#ffffff")
        let gray = paintedValue("theme.probe.sheet", bases: ["#777777"])
        XCTAssertEqual([gray["ink"], gray["system"], gray["error"], gray["switch"]],
                       ["#000000", "#ffffff", "#000000", "#cccccc"])
        XCTAssertEqual(gray["prompt"], "#999999")

        // The accent equals the error red. Both keep the saved color. Status
        // marks carry a shape and a word, which AccountSyncTests covers.
        useCustom(base: "#121323", ink: "#e7e1d7", accent: "#f87171")
        let red = paintedValue("theme.probe.sheet", bases: ["#121323"])
        XCTAssertEqual([red["accent"], red["error"]], ["#f87171", "#f87171"])
        tap("theme.done")
        XCTAssertTrue(button("theme.done").waitForNonExistence(timeout: 5))

        // The saved colors are the three that were typed.
        tap("account.theme")
        tap("theme.custom.edit")
        XCTAssertTrue(app.textFields["theme.custom.base.hex"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["theme.custom.base.hex"].value as? String, "#121323")
        XCTAssertEqual(app.textFields["theme.custom.ink.hex"].value as? String, "#e7e1d7")
        XCTAssertEqual(app.textFields["theme.custom.accent.hex"].value as? String, "#f87171")
    }

    func testLargeTextKeepsThemedSheetActionsReachable() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"])
        openThemes()
        tap("theme.option.plum")
        painted("theme.probe.sheet", plum)
        tap("theme.done")
        XCTAssertTrue(button("theme.done").waitForNonExistence(timeout: 5))
        tap("account.backups")
        painted("theme.probe.surface", plum)
        let files = button("backup.programFiles")
        reveal(files)
        // Preserve the 44 pt target across fractional scroll offsets, as in NavigationTests.
        XCTAssertGreaterThanOrEqual(files.frame.height, CGFloat(44) - 1e-9)
        XCTAssertLessThanOrEqual(files.frame.maxX, app.frame.maxX)
    }
}
