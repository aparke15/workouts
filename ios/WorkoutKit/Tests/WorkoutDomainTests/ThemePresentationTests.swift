import Foundation
import XCTest
@testable import WorkoutDomain

/// How the phone paints a theme: the web's tokens, with the pairs the web
/// never checks made readable. The saved colors never change.
final class ThemePresentationTests: XCTestCase {
    private func named(_ tokens: ThemeTokens) -> [(String, Int)] {
        [("base", tokens.base), ("panel", tokens.panel), ("raised", tokens.raised), ("pressed", tokens.pressed),
         ("line", tokens.line), ("ink", tokens.ink), ("dim", tokens.dim), ("faint", tokens.faint),
         ("on-ink", tokens.onInk), ("ink-pressed", tokens.inkPressed), ("hit", tokens.hit), ("on-hit", tokens.onHit),
         ("miss", tokens.miss), ("bad", tokens.bad), ("bad-line", tokens.badLine), ("bad-pressed", tokens.badPressed)]
    }

    private func cases() throws -> [RecordValue] {
        try XCTUnwrap(RecordValue(json: Data(presentationCases.utf8))["cases"].elements)
    }

    func testBuiltInThemesPaintUnchanged() {
        XCTAssertEqual(BuiltInTheme.all.count, 26)
        var hitText: [String] = []
        var missText: [String] = []
        for theme in BuiltInTheme.all {
            let shown = ResolvedTheme(theme).presentation
            XCTAssertEqual(shown.tokens, theme.tokens, theme.id)
            XCTAssertFalse(shown.adjusted, theme.id)
            XCTAssertEqual(shown.switchOn, theme.tokens.hit, theme.id)
            XCTAssertEqual(shown.systemTint, theme.tokens.ink, theme.id)
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(shown.filled, 0xffffff), ThemePresentation.minMark, theme.id)
            if shown.hitText != theme.tokens.hit { hitText.append(theme.id) }
            if shown.missText != theme.tokens.miss { missText.append(theme.id) }
        }
        // Normal-sized accent or warning text on a card is short of 4.5:1 in these
        // light themes. Only that text is strengthened. Fills and marks keep the token.
        XCTAssertEqual(hitText, ["sand", "cream", "parchment", "wheat"])
        XCTAssertEqual(missText, ["sand", "mist", "blush", "lilac", "wheat"])
    }

    func testCustomCopyOfABuiltInThemeOnlyMovesTheErrorColor() {
        // "Start from a theme" copies three colors. The error and warning colors
        // then come from the two fixed sets, which the warm themes had replaced.
        var adjusted: [String] = []
        for theme in BuiltInTheme.all {
            let custom = CustomTheme(from: theme)
            var shown = custom.presentation.tokens
            if custom.presentation.adjusted { adjusted.append(theme.id) }
            shown.bad = custom.tokens.bad
            XCTAssertEqual(shown, custom.tokens, theme.id)
        }
        XCTAssertEqual(adjusted, ["espresso", "walnut", "cocoa", "wheat"])
    }

    func testBoundaryPalettesMatchTheDesktopReplay() throws {
        let cases = try cases()
        XCTAssertEqual(cases.count, 12)
        for web in cases {
            let name = web["name"].text ?? ""
            let theme = try XCTUnwrap(CustomTheme(web["theme"]), name)
            XCTAssertTrue(theme.check.ok, name)
            XCTAssertEqual(theme.scheme.rawValue, web["scheme"].text, name)
            let shown = theme.presentation
            for (token, value) in named(shown.tokens) {
                XCTAssertEqual(ThemeColor.hex(value), web["tokens"][token].text, "\(name) \(token)")
            }
            XCTAssertEqual(shown.adjusted, web["adjusted"] == true, name)
            XCTAssertEqual(ThemeColor.hex(shown.hitText), web["hitText"].text, name)
            XCTAssertEqual(ThemeColor.hex(shown.missText), web["missText"].text, name)
            XCTAssertEqual(ThemeColor.hex(shown.switchOn), web["switchOn"].text, name)
            XCTAssertEqual(ThemeColor.hex(shown.filled), web["filled"].text, name)
            XCTAssertEqual(ThemeColor.hex(shown.systemTint), web["systemTint"].text, name)
            XCTAssertEqual(ThemeColor.hex(shown.systemPrompt), web["systemPrompt"].text, name)
            // The scrim is not part of the comparison and never moves.
            XCTAssertEqual([shown.tokens.scrim, Int(shown.tokens.scrimOpacity * 10)],
                           [theme.tokens.scrim, Int(theme.tokens.scrimOpacity * 10)], name)
        }
    }

    func testEveryPaintedPairIsReadable() throws {
        let customs = try cases().compactMap { CustomTheme($0["theme"]) } + BuiltInTheme.all.map(CustomTheme.init(from:))
        XCTAssertEqual(customs.count, 38)
        for theme in customs {
            let shown = theme.presentation
            let t = shown.tokens
            let label = "\(theme.record)"
            // The three chosen colors and the borders are never moved.
            XCTAssertEqual([t.base, t.ink, t.line, t.onInk],
                           [theme.base, theme.ink, theme.tokens.line, theme.base], label)
            for surface in [t.base, t.panel, t.raised] {
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.ink, surface), ThemePresentation.minText, label)
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.dim, surface), ThemePresentation.minText, label)
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.bad, surface), ThemePresentation.minText, label)
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.hit, surface), ThemePresentation.minMark, label)
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.miss, surface), ThemePresentation.minMark, label)
            }
            // Normal-sized colored text sits on the page and on cards.
            for surface in [t.base, t.panel] {
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(shown.hitText, surface), ThemePresentation.minText, label)
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(shown.missText, surface), ThemePresentation.minText, label)
            }
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.onHit, t.hit), ThemePresentation.minText, label)
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.onInk, t.ink), ThemePresentation.minText, label)
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.onInk, t.inkPressed), ThemePresentation.minMark, label)
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.bad, t.badPressed), ThemePresentation.minMark, label)
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(shown.switchOn, 0xffffff), ThemePresentation.minKnob, label)
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(shown.filled, 0xffffff), ThemePresentation.minMark, label)
            let surface = try XCTUnwrap(ThemePresentation.systemSurface[theme.scheme])
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(shown.filled, surface), ThemePresentation.minMark, label)
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(shown.systemTint, surface), ThemePresentation.minText, label)
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(shown.systemPrompt, surface), ThemePresentation.minText, label)
        }
    }

    func testWhatThreeColorsCannotSettle() {
        // Text at the 4.5:1 floor leaves no room for a card step. Cards go flat and keep their border.
        let floor = CustomTheme(base: 0xffffff, ink: 0x767676, accent: 0x949494)
        XCTAssertLessThan(ThemeColor.contrast(floor.tokens.ink, floor.tokens.raised), ThemePresentation.minText)
        XCTAssertEqual(floor.presentation.tokens.raised, 0xffffff)
        XCTAssertEqual(floor.presentation.tokens.line, floor.tokens.line)
        XCTAssertTrue(floor.presentation.adjusted)

        // The fixed error red fails on this mid-tone page, so the error color becomes the text color.
        let gray = CustomTheme(base: 0x777777, ink: 0x000000, accent: 0xffffff)
        XCTAssertEqual(gray.scheme, .dark)
        XCTAssertLessThan(ThemeColor.contrast(gray.tokens.bad, gray.tokens.raised), 2)
        XCTAssertEqual(gray.presentation.tokens.bad, gray.ink)
        // The system draws its dark sheets under this theme. Black text would vanish there.
        XCTAssertEqual(gray.presentation.systemTint, 0xffffff)
        // Explicit prompts in rounded fields use the system background, even on a custom page.
        XCTAssertNotEqual(gray.presentation.systemPrompt, gray.presentation.tokens.dim)
        XCTAssertNotEqual(gray.presentation.systemPrompt, gray.presentation.systemTint)
        // A white accent hides a white knob.
        XCTAssertNotEqual(gray.presentation.switchOn, gray.accent)

        // The accent can equal secondary text or the error color. Marks need a shape or a word.
        let quiet = CustomTheme(base: 0x000000, ink: 0xffffff, accent: 0xb3b3b3)
        XCTAssertEqual(quiet.presentation.tokens.hit, quiet.presentation.tokens.dim)
        let red = CustomTheme(base: 0x121323, ink: 0xe7e1d7, accent: 0xf87171)
        XCTAssertEqual(red.presentation.tokens.hit, red.presentation.tokens.bad)
    }

    func testSecondaryTextIsCheckedOnEverySurface() {
        // Mixing two hues is not monotonic. The web's secondary text passes
        // on a raised card here and fails on the page and on a card.
        let hues = CustomTheme(base: 0xc00d4f, ink: 0x0cfece, accent: 0xffffff)
        XCTAssertTrue(hues.check.ok)
        XCTAssertGreaterThanOrEqual(ThemeColor.contrast(hues.tokens.dim, hues.tokens.raised), ThemePresentation.minText)
        XCTAssertLessThan(ThemeColor.contrast(hues.tokens.dim, hues.tokens.base), ThemePresentation.minText)
        XCTAssertLessThan(ThemeColor.contrast(hues.tokens.dim, hues.tokens.panel), ThemePresentation.minText)
        let shown = hues.presentation.tokens
        XCTAssertNotEqual(shown.dim, hues.tokens.dim)
        for surface in [shown.base, shown.panel, shown.raised] {
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(shown.dim, surface), ThemePresentation.minText)
        }
    }

    func testPressedPrimaryFillKeepsItsLabel() {
        let theme = CustomTheme(base: 0x5401cb, ink: 0x15d11a, accent: 0xffffff)
        XCTAssertTrue(theme.check.ok)
        XCTAssertLessThan(ThemeColor.contrast(theme.tokens.onInk, theme.tokens.inkPressed), ThemePresentation.minMark)
        let shown = theme.presentation.tokens
        XCTAssertGreaterThanOrEqual(ThemeColor.contrast(shown.onInk, shown.inkPressed), ThemePresentation.minMark)
        // The pressed fill still differs from the resting one, by a shorter step.
        XCTAssertNotEqual(shown.inkPressed, shown.ink)
        XCTAssertLessThan(ThemeColor.contrast(shown.ink, shown.inkPressed),
                          ThemeColor.contrast(theme.tokens.ink, theme.tokens.inkPressed))
    }

    func testSavedColorsAndResolutionStayAsTheyWere() {
        let floor = CustomTheme(base: 0xffffff, ink: 0x767676, accent: 0x949494)
        XCTAssertEqual(floor.record, ["base": "#ffffff", "ink": "#767676", "accent": "#949494"])
        let setting = ThemeSetting(name: .custom, custom: floor)
        XCTAssertEqual(setting.readable, setting)
        let resolved = setting.resolved(system: .dark)
        // The web's tokens stay the resolved ones. Painting is a separate step.
        XCTAssertEqual(resolved.tokens, floor.tokens)
        XCTAssertEqual(resolved.presentation, floor.presentation)
        XCTAssertNotEqual(resolved.presentation.tokens, resolved.tokens)
        XCTAssertEqual(ThemeSetting(name: .system, custom: floor).resolved(system: .light).presentation.tokens,
                       BuiltInTheme.paper.tokens)
    }
}

// Written by THEME_STAGE=write pnpm exec vitest run --dir ios ios/scripts/theme-presentation.test.ts
// BEGIN theme presentation cases
private let presentationCases = ##"""
{
"cases": [
{"name":"white floor","theme":{"base":"#ffffff","ink":"#767676","accent":"#949494"},"scheme":"light","tokens":{"base":"#ffffff","panel":"#ffffff","raised":"#ffffff","pressed":"#ffffff","line":"#e4e4e4","ink":"#767676","dim":"#767676","faint":"#bbbbbb","on-ink":"#ffffff","ink-pressed":"#919191","hit":"#949494","on-hit":"#000000","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2"},"adjusted":true,"hitText":"#767676","missText":"#b45309","switchOn":"#949494","filled":"#858585","systemTint":"#000000","systemPrompt":"#6a6a6a"},
{"name":"black floor","theme":{"base":"#000000","ink":"#757575","accent":"#5a5a5a"},"scheme":"dark","tokens":{"base":"#000000","panel":"#010101","raised":"#010101","pressed":"#030303","line":"#171717","ink":"#757575","dim":"#757575","faint":"#3b3b3b","on-ink":"#000000","ink-pressed":"#5e5e5e","hit":"#5a5a5a","on-hit":"#ffffff","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a"},"adjusted":true,"hitText":"#757575","missText":"#fbbf24","switchOn":"#5a5a5a","filled":"#7b7b7b","systemTint":"#ffffff","systemPrompt":"#9e9e9e"},
{"name":"medium gray","theme":{"base":"#777777","ink":"#000000","accent":"#ffffff"},"scheme":"dark","tokens":{"base":"#777777","panel":"#767676","raised":"#767676","pressed":"#747474","line":"#5f5f5f","ink":"#000000","dim":"#000000","faint":"#3c3c3c","on-ink":"#777777","ink-pressed":"#181818","hit":"#ffffff","on-hit":"#000000","miss":"#322607","bad":"#000000","bad-line":"#7f1d1d","bad-pressed":"#747474"},"adjusted":true,"hitText":"#000000","missText":"#050401","switchOn":"#cccccc","filled":"#808080","systemTint":"#ffffff","systemPrompt":"#999999"},
{"name":"green gray","theme":{"base":"#738373","ink":"#080810","accent":"#ffffff"},"scheme":"dark","tokens":{"base":"#738373","panel":"#707f70","raised":"#6d7c6e","pressed":"#677568","line":"#5e6a5f","ink":"#080810","dim":"#080810","faint":"#3e4642","on-ink":"#738373","ink-pressed":"#1d2124","hit":"#ffffff","on-hit":"#000000","miss":"#392d14","bad":"#080810","bad-line":"#7f1d1d","bad-pressed":"#677568"},"adjusted":true,"hitText":"#080810","missText":"#0d0c10","switchOn":"#cccccc","filled":"#808080","systemTint":"#ffffff","systemPrompt":"#9c9c9f"},
{"name":"slate","theme":{"base":"#455365","ink":"#f4f7fc","accent":"#fdd343"},"scheme":"dark","tokens":{"base":"#455365","panel":"#505d6e","raised":"#586576","pressed":"#6c7786","line":"#687483","ink":"#f4f7fc","dim":"#e3e7ed","faint":"#9da5b1","on-ink":"#455365","ink-pressed":"#d1d6de","hit":"#fdd343","on-hit":"#000000","miss":"#fbbf24","bad":"#f5dce0","bad-line":"#7f1d1d","bad-pressed":"#450a0a"},"adjusted":true,"hitText":"#fdd343","missText":"#f9d065","switchOn":"#fdd343","filled":"#987f28","systemTint":"#f4f7fc","systemPrompt":"#e3e7ed"},
{"name":"pale dark","theme":{"base":"#a8a8a8","ink":"#000000","accent":"#000080"},"scheme":"dark","tokens":{"base":"#a8a8a8","panel":"#9e9e9e","raised":"#969696","pressed":"#838383","line":"#868686","ink":"#000000","dim":"#2a2a2a","faint":"#545454","on-ink":"#a8a8a8","ink-pressed":"#222222","hit":"#000080","on-hit":"#ffffff","miss":"#4b390b","bad":"#4a2222","bad-line":"#7f1d1d","bad-pressed":"#838383"},"adjusted":true,"hitText":"#000080","missText":"#44330a","switchOn":"#000080","filled":"#8080c0","systemTint":"#ffffff","systemPrompt":"#959595"},
{"name":"accent is secondary text","theme":{"base":"#000000","ink":"#ffffff","accent":"#b3b3b3"},"scheme":"dark","tokens":{"base":"#000000","panel":"#0f0f0f","raised":"#1c1c1c","pressed":"#383838","line":"#333333","ink":"#ffffff","dim":"#b3b3b3","faint":"#808080","on-ink":"#000000","ink-pressed":"#cccccc","hit":"#b3b3b3","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a"},"adjusted":false,"hitText":"#b3b3b3","missText":"#fbbf24","switchOn":"#b3b3b3","filled":"#8f8f8f","systemTint":"#ffffff","systemPrompt":"#b3b3b3"},
{"name":"accent is the error red","theme":{"base":"#121323","ink":"#e7e1d7","accent":"#f87171"},"scheme":"dark","tokens":{"base":"#121323","panel":"#1f1f2e","raised":"#292a37","pressed":"#41404b","line":"#3d3c47","ink":"#e7e1d7","dim":"#a7a3a1","faint":"#7d7a7d","on-ink":"#121323","ink-pressed":"#bcb8b3","hit":"#f87171","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a"},"adjusted":false,"hitText":"#f87171","missText":"#fbbf24","switchOn":"#f87171","filled":"#df6666","systemTint":"#e7e1d7","systemPrompt":"#a7a3a1"},
{"name":"orange on navy","theme":{"base":"#0b1220","ink":"#e8eefc","accent":"#ffaa00"},"scheme":"dark","tokens":{"base":"#0b1220","panel":"#181f2d","raised":"#232a38","pressed":"#3c4250","line":"#373e4c","ink":"#e8eefc","dim":"#a6acba","faint":"#7a808e","on-ink":"#0b1220","ink-pressed":"#bcc2d0","hit":"#ffaa00","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a"},"adjusted":false,"hitText":"#ffaa00","missText":"#fbbf24","switchOn":"#ffaa00","filled":"#b37700","systemTint":"#e8eefc","systemPrompt":"#a6acba"},
{"name":"warm","theme":{"base":"#f4ede3","ink":"#413734","accent":"#9a543a"},"scheme":"light","tokens":{"base":"#f4ede3","panel":"#e9e2d9","raised":"#e0d9d0","pressed":"#cdc5bd","line":"#d0c9c0","ink":"#413734","dim":"#655b57","faint":"#9b928c","on-ink":"#f4ede3","ink-pressed":"#655b57","hit":"#9a543a","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2"},"adjusted":false,"hitText":"#915139","missText":"#9d4d12","switchOn":"#9a543a","filled":"#9a543a","systemTint":"#413734","systemPrompt":"#655b57"},
{"name":"two hues","theme":{"base":"#c00d4f","ink":"#0cfece","accent":"#ffffff"},"scheme":"dark","tokens":{"base":"#c00d4f","panel":"#b51b57","raised":"#ac285d","pressed":"#98426b","line":"#9c3d68","ink":"#0cfece","dim":"#10f9cc","faint":"#66868f","on-ink":"#c00d4f","ink-pressed":"#30ceb5","hit":"#ffffff","on-hit":"#000000","miss":"#fbbf24","bad":"#0cfece","bad-line":"#7f1d1d","bad-pressed":"#450a0a"},"adjusted":true,"hitText":"#ffffff","missText":"#0cfece","switchOn":"#cccccc","filled":"#808080","systemTint":"#0cfece","systemPrompt":"#10f9cc"},
{"name":"pressed fill","theme":{"base":"#5401cb","ink":"#15d11a","accent":"#ffffff"},"scheme":"dark","tokens":{"base":"#5401cb","panel":"#500dc0","raised":"#4d18b8","pressed":"#462fa4","line":"#472ba8","ink":"#15d11a","dim":"#15d11a","faint":"#356973","on-ink":"#5401cb","ink-pressed":"#20ac3a","hit":"#ffffff","on-hit":"#000000","miss":"#fbbf24","bad":"#15d11a","bad-line":"#7f1d1d","bad-pressed":"#450a0a"},"adjusted":true,"hitText":"#ffffff","missText":"#fbbf24","switchOn":"#cccccc","filled":"#808080","systemTint":"#15d11a","systemPrompt":"#15d11a"}
]
}
"""##
// END theme presentation cases
