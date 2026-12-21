import Foundation
import XCTest
@testable import WorkoutDomain

final class ThemePaletteTests: XCTestCase {
    private func cases(_ key: String) throws -> [RecordValue] {
        try XCTUnwrap(RecordValue(json: Data(webCases.utf8))[key].elements)
    }

    private func named(_ tokens: ThemeTokens) -> [(String, Int)] {
        [("base", tokens.base), ("panel", tokens.panel), ("raised", tokens.raised), ("pressed", tokens.pressed),
         ("line", tokens.line), ("ink", tokens.ink), ("dim", tokens.dim), ("faint", tokens.faint),
         ("on-ink", tokens.onInk), ("ink-pressed", tokens.inkPressed), ("hit", tokens.hit), ("on-hit", tokens.onHit),
         ("miss", tokens.miss), ("bad", tokens.bad), ("bad-line", tokens.badLine), ("bad-pressed", tokens.badPressed)]
    }

    func testFailingRatiosThatRoundUpToTheMinimum() {
        let check = CustomTheme(base: 0x777777, ink: 0xffffff, accent: 0xa3e635).check
        XCTAssertFalse(check.ok)
        XCTAssertLessThan(check.text, ThemeCheck.minText)
        XCTAssertLessThan(check.accent, ThemeCheck.minAccent)
        XCTAssertEqual(ThemeCheck.ratio(check.text), "4.5")
        XCTAssertEqual(ThemeCheck.ratio(check.accent), "3.0")
        XCTAssertEqual(check.problems, [
            "Text is hard to read on that background (just below 4.5:1).",
            "The accent doesn’t stand out from the background (just below 3:1).",
        ])
    }

    func testCustomTokensChecksAndSchemesMatchWeb() throws {
        let custom = try cases("custom")
        XCTAssertEqual(custom.count, BuiltInTheme.all.count + 6)
        for web in custom {
            let theme = try XCTUnwrap(CustomTheme(web["theme"]), "\(web["theme"])")
            XCTAssertEqual(theme.scheme.rawValue, web["scheme"].text)
            let check = theme.check
            XCTAssertEqual(check.ok, web["ok"] == true)
            XCTAssertEqual(check.text, try XCTUnwrap(web["text"].number), accuracy: 1e-9)
            XCTAssertEqual(check.accent, try XCTUnwrap(web["accent"].number), accuracy: 1e-9)
            XCTAssertEqual([ThemeCheck.ratio(check.text), ThemeCheck.ratio(check.accent)],
                           web["fixed"].elements?.compactMap(\.text))
            XCTAssertEqual(check.problems.count, web["problems"].int)
            let tokens = theme.tokens
            for (name, value) in named(tokens) {
                XCTAssertEqual(ThemeColor.hex(value), web["tokens"][name].text?.lowercased(), "\(web["theme"]) \(name)")
            }
            let scrim = try XCTUnwrap(web["tokens"]["scrim"].text)
            XCTAssertEqual(scrim, tokens.scrimOpacity == 0.4 ? "rgb(0 0 0 / 0.4)" : "rgb(0 0 0 / 0.7)")
            XCTAssertEqual(tokens.scrim, 0)
        }
    }

    func testSettingsReadLikeGetAccountSettings() throws {
        let settings = try cases("settings")
        XCTAssertEqual(settings.count, 8)
        for web in settings {
            var row: RecordValue?
            if var fields = web["row"].fields {
                fields["id"] = "settings"
                fields["createdAt"] = 1
                fields["updatedAt"] = 2
                row = .object(fields)
            }
            let setting = ThemeSetting(row: row)
            XCTAssertEqual(setting.name.rawValue, web["theme"].text, "\(web["row"])")
            XCTAssertEqual(setting.custom, web["custom"] == .null ? nil : CustomTheme(web["custom"]), "\(web["row"])")
        }
        XCTAssertEqual(ThemeSetting(row: nil), .default)
        XCTAssertEqual(ThemeSetting.default.name, .builtIn("midnight"))
        XCTAssertEqual(ThemeSetting(row: ["id": "settings", "theme": "unknown"]).name, .default)
        XCTAssertNil(ThemeSetting(row: ["id": "settings", "theme": "custom",
                                        "customTheme": ["base": "#000000", "ink": "#fff", "accent": "#a3e635"]]).custom)
    }

    func testBuiltInThemesAreReadable() {
        // src/domain/theme.test.ts: every built-in theme is readable.
        XCTAssertEqual(BuiltInTheme.all.count, 26)
        XCTAssertEqual(Set(BuiltInTheme.all.map(\.id)).count, 26)
        XCTAssertEqual(BuiltInTheme.all.filter { $0.scheme == .dark }.count, 13)
        for theme in BuiltInTheme.all {
            let t = theme.tokens
            for background in [t.base, t.panel, t.raised] {
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.ink, background), 4.5, theme.id)
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.dim, background), 4.5, theme.id)
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.hit, background), 3, theme.id)
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.miss, background), 3, theme.id)
                XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.bad, background), 4.5, theme.id)
            }
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.onInk, t.ink), 4.5, theme.id)
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.onHit, t.hit), 4.5, theme.id)
            XCTAssertGreaterThanOrEqual(ThemeColor.contrast(t.faint, t.base), 3, theme.id)
            XCTAssertEqual(ThemeColor.scheme(of: t.base), theme.scheme, theme.id)
            XCTAssertTrue(CustomTheme(from: theme).check.ok, theme.id)
        }
        XCTAssertEqual(BuiltInTheme.named("contrast")?.title, "High contrast")
    }

    func testNamesColorsAndResolution() {
        XCTAssertEqual(ThemeName.all.first, "system")
        XCTAssertEqual(ThemeName.all.last, "custom")
        XCTAssertEqual(ThemeName.all.count, 28)
        for raw in ThemeName.all { XCTAssertEqual(ThemeName(rawValue: raw)?.rawValue, raw) }
        XCTAssertNil(ThemeName(rawValue: "Midnight"))

        XCTAssertEqual(ThemeColor.parse("#ABCdef"), 0xabcdef)
        for bad in ["#12345", "123456", "#12345g", "#1234567", "", "#ＡＢＣＤＥＦ"] { XCTAssertNil(ThemeColor.parse(bad), bad) }
        XCTAssertEqual(ThemeColor.hex(0x0a0b0c), "#0a0b0c")
        XCTAssertEqual(ThemeColor.mix(0x000000, 0xffffff, 0.5), 0x808080)
        XCTAssertEqual(ThemeColor.contrast(0x000000, 0xffffff), 21, accuracy: 0.01)
        XCTAssertEqual(ThemeColor.contrast(0x777777, 0x777777), 1)
        XCTAssertEqual(ThemeColor.textOn(0xa3e635), 0x000000)
        XCTAssertEqual(ThemeColor.textOn(0x15803d), 0xffffff)
        XCTAssertEqual(ThemeColor.scheme(of: 0xfbf7f0), .light)
        XCTAssertEqual(ThemeColor.scheme(of: 0x0b1220), .dark)

        let failing = CustomTheme(base: 0x777777, ink: 0x888888, accent: 0x7a7a7a).check
        XCTAssertFalse(failing.ok)
        XCTAssertEqual(failing.problems.count, 2)
        XCTAssertTrue(failing.summary.hasPrefix("Text is hard to read on that background ("))
        XCTAssertEqual(CustomTheme(base: 0, ink: 0xffffff, accent: 0xa3e635).check.summary,
                       "Readable: text 21.0:1, accent 13.9:1.")

        XCTAssertEqual(CustomTheme(from: .midnight), CustomTheme(base: 0x000000, ink: 0xfafafa, accent: 0xa3e635))
        XCTAssertEqual(CustomTheme(from: .midnight).record,
                       ["base": "#000000", "ink": "#fafafa", "accent": "#a3e635"])
        let system = ThemeSetting(name: .system, custom: nil)
        XCTAssertEqual(system.resolved(system: .dark), ResolvedTheme(.midnight))
        XCTAssertEqual(system.resolved(system: .light), ResolvedTheme(.paper))
        XCTAssertEqual(ThemeSetting(name: .builtIn("sand"), custom: nil).resolved(system: .dark).scheme, .light)
        XCTAssertEqual(ThemeSetting(name: .custom, custom: nil).resolved(system: .light), ResolvedTheme(.midnight))
        let navy = CustomTheme(base: 0x0b1220, ink: 0xe8eefc, accent: 0x5eead4)
        let custom = ThemeSetting(name: .custom, custom: navy).resolved(system: .light)
        XCTAssertEqual([custom.id, custom.scheme.rawValue], ["custom", "dark"])
        XCTAssertEqual(custom.tokens, navy.tokens)
    }
}

// Written by THEME_STAGE=write pnpm exec vitest run --dir ios ios/scripts/themes.test.ts
// BEGIN web theme cases
private let webCases = ##"""
{
"custom": [
{"theme":{"base":"#000000","ink":"#fafafa","accent":"#a3e635"},"scheme":"dark","ok":true,"text":20.119467064985724,"accent":13.927440073683739,"fixed":["20.1","13.9"],"problems":0,"tokens":{"base":"#000000","panel":"#0f0f0f","raised":"#1c1c1c","pressed":"#373737","line":"#323232","ink":"#fafafa","dim":"#afafaf","faint":"#7d7d7d","on-ink":"#000000","ink-pressed":"#c8c8c8","hit":"#a3e635","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#18181b","ink":"#f4f4f5","accent":"#a3e635"},"scheme":"dark","ok":true,"text":16.118381484528566,"accent":11.749961139249672,"fixed":["16.1","11.7"],"problems":0,"tokens":{"base":"#18181b","panel":"#252528","raised":"#303033","pressed":"#48484b","line":"#444447","ink":"#f4f4f5","dim":"#b2b2b4","faint":"#868688","on-ink":"#18181b","ink-pressed":"#c8c8c9","hit":"#a3e635","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#0b1220","ink":"#e8eefc","accent":"#5eead4"},"scheme":"dark","ok":true,"text":16.107780940748814,"accent":12.656602051628372,"fixed":["16.1","12.7"],"problems":0,"tokens":{"base":"#0b1220","panel":"#181f2d","raised":"#232a38","pressed":"#3c4250","line":"#373e4c","ink":"#e8eefc","dim":"#a6acba","faint":"#7a808e","on-ink":"#0b1220","ink-pressed":"#bcc2d0","hit":"#5eead4","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#0b1510","ink":"#e7f3ec","accent":"#6ee7b7"},"scheme":"dark","ok":true,"text":16.3238360526981,"accent":12.203202904072768,"fixed":["16.3","12.2"],"problems":0,"tokens":{"base":"#0b1510","panel":"#18221d","raised":"#232d28","pressed":"#3b4640","line":"#37413c","ink":"#e7f3ec","dim":"#a5b0aa","faint":"#79847e","on-ink":"#0b1510","ink-pressed":"#bbc7c0","hit":"#6ee7b7","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#150c1d","ink":"#f4ecfb","accent":"#f0abfc"},"scheme":"dark","ok":true,"text":16.546486160246086,"accent":10.828973959900521,"fixed":["16.5","10.8"],"problems":0,"tokens":{"base":"#150c1d","panel":"#22192a","raised":"#2e2535","pressed":"#463d4e","line":"#423949","ink":"#f4ecfb","dim":"#b1a9b8","faint":"#857c8c","on-ink":"#150c1d","ink-pressed":"#c7bfcf","hit":"#f0abfc","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#17100d","ink":"#faeee7","accent":"#fb923c"},"scheme":"dark","ok":true,"text":16.525601968207198,"accent":8.311521737051061,"fixed":["16.5","8.3"],"problems":0,"tokens":{"base":"#17100d","panel":"#251d1a","raised":"#302825","pressed":"#49413d","line":"#443c39","ink":"#faeee7","dim":"#b6aba6","faint":"#897f7a","on-ink":"#17100d","ink-pressed":"#cdc2bb","hit":"#fb923c","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#1d2021","ink":"#ebdbb2","accent":"#b8bb26"},"scheme":"dark","ok":true,"text":11.95176123994368,"accent":7.943569411775827,"fixed":["12.0","7.9"],"problems":0,"tokens":{"base":"#1d2021","panel":"#292b2a","raised":"#343531","pressed":"#4a4941","line":"#46453e","ink":"#ebdbb2","dim":"#ada387","faint":"#847e6a","on-ink":"#1d2021","ink-pressed":"#c2b695","hit":"#b8bb26","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#282828","ink":"#ebdbb2","accent":"#b8bb26"},"scheme":"dark","ok":true,"text":10.74706817440964,"accent":7.142887169733334,"fixed":["10.7","7.1"],"problems":0,"tokens":{"base":"#282828","panel":"#343330","raised":"#3d3c37","pressed":"#534f46","line":"#4f4c44","ink":"#ebdbb2","dim":"#b1a589","faint":"#8a826d","on-ink":"#282828","ink-pressed":"#c4b796","hit":"#b8bb26","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#32302f","ink":"#ebdbb2","accent":"#b8bb26"},"scheme":"dark","ok":true,"text":9.57073387847615,"accent":6.361053183628359,"fixed":["9.6","6.4"],"problems":0,"tokens":{"base":"#32302f","panel":"#3d3a37","raised":"#46433d","pressed":"#5b564c","line":"#575249","ink":"#ebdbb2","dim":"#bdb091","faint":"#8f8671","on-ink":"#32302f","ink-pressed":"#c6b998","hit":"#b8bb26","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#2a0e1c","ink":"#fbeaf0","accent":"#f9a8d4"},"scheme":"dark","ok":true,"text":15.389426593477086,"accent":9.82969853747209,"fixed":["15.4","9.8"],"problems":0,"tokens":{"base":"#2a0e1c","panel":"#371b29","raised":"#412633","pressed":"#583e4b","line":"#543a46","ink":"#fbeaf0","dim":"#bca8b0","faint":"#937c86","on-ink":"#2a0e1c","ink-pressed":"#d1bec6","hit":"#f9a8d4","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#2b1411","ink":"#fbecea","accent":"#fda4af"},"scheme":"dark","ok":true,"text":15.103237618666567,"accent":9.171668554897682,"fixed":["15.1","9.2"],"problems":0,"tokens":{"base":"#2b1411","panel":"#37211e","raised":"#422c29","pressed":"#594441","line":"#553f3c","ink":"#fbecea","dim":"#bdaba9","faint":"#93807e","on-ink":"#2b1411","ink-pressed":"#d1c1bf","hit":"#fda4af","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#260a10","ink":"#ffeef0","accent":"#fb7185"},"scheme":"dark","ok":true,"text":16.53565975627284,"accent":6.884763475099451,"fixed":["16.5","6.9"],"problems":0,"tokens":{"base":"#260a10","panel":"#33181d","raised":"#3e2329","pressed":"#563c41","line":"#51383d","ink":"#ffeef0","dim":"#beaaad","faint":"#937c80","on-ink":"#260a10","ink-pressed":"#d4c0c3","hit":"#fb7185","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#000000","ink":"#ffffff","accent":"#22d3ee"},"scheme":"dark","ok":true,"text":21,"accent":11.620331803174706,"fixed":["21.0","11.6"],"problems":0,"tokens":{"base":"#000000","panel":"#0f0f0f","raised":"#1c1c1c","pressed":"#383838","line":"#333333","ink":"#ffffff","dim":"#b3b3b3","faint":"#808080","on-ink":"#000000","ink-pressed":"#cccccc","hit":"#22d3ee","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#ffffff","ink":"#18181b","accent":"#15803d"},"scheme":"light","ok":true,"text":17.71676507806213,"accent":5.0155974781114745,"fixed":["17.7","5.0"],"problems":0,"tokens":{"base":"#ffffff","panel":"#f1f1f1","raised":"#e6e6e6","pressed":"#cccccd","line":"#d1d1d1","ink":"#18181b","dim":"#5d5d5f","faint":"#8c8c8d","on-ink":"#ffffff","ink-pressed":"#464649","hit":"#15803d","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#fbf7f0","ink":"#292017","accent":"#3f7d20"},"scheme":"light","ok":true,"text":14.973728524238517,"accent":4.720603008793853,"fixed":["15.0","4.7"],"problems":0,"tokens":{"base":"#fbf7f0","panel":"#eeeae3","raised":"#e4dfd8","pressed":"#cdc8c0","line":"#d1ccc5","ink":"#292017","dim":"#686158","faint":"#928c84","on-ink":"#fbf7f0","ink-pressed":"#534b42","hit":"#3f7d20","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#f5f8fc","ink":"#0f1a2b","accent":"#0f766e"},"scheme":"light","ok":true,"text":16.38892863081983,"accent":5.1383682654698895,"fixed":["16.4","5.1"],"problems":0,"tokens":{"base":"#f5f8fc","panel":"#e7ebef","raised":"#dce0e5","pressed":"#c2c7ce","line":"#c7ccd2","ink":"#0f1a2b","dim":"#545d6a","faint":"#828994","on-ink":"#f5f8fc","ink-pressed":"#3d4655","hit":"#0f766e","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#f4f7f2","ink":"#18241b","accent":"#2f6b3a"},"scheme":"light","ok":true,"text":14.86829710974368,"accent":5.915625680056467,"fixed":["14.9","5.9"],"problems":0,"tokens":{"base":"#f4f7f2","panel":"#e7eae5","raised":"#dce0da","pressed":"#c4c9c3","line":"#c8cdc7","ink":"#18241b","dim":"#5a635c","faint":"#868e87","on-ink":"#f4f7f2","ink-pressed":"#444e46","hit":"#2f6b3a","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#fff7f9","ink":"#2b1219","accent":"#be185d"},"scheme":"light","ok":true,"text":16.55827919213782,"accent":5.728401055051951,"fixed":["16.6","5.7"],"problems":0,"tokens":{"base":"#fff7f9","panel":"#f2e9ec","raised":"#e8dee0","pressed":"#d0c5c8","line":"#d5c9cc","ink":"#2b1219","dim":"#6b575c","faint":"#958589","on-ink":"#fff7f9","ink-pressed":"#554046","hit":"#be185d","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#f9f7fe","ink":"#1d1631","accent":"#6d28d9"},"scheme":"light","ok":true,"text":16.315106942535635,"accent":6.6865178167768144,"fixed":["16.3","6.7"],"problems":0,"tokens":{"base":"#f9f7fe","panel":"#eceaf2","raised":"#e1dee7","pressed":"#c9c6d1","line":"#cdcad5","ink":"#1d1631","dim":"#5f5a6f","faint":"#8b8798","on-ink":"#f9f7fe","ink-pressed":"#49435a","hit":"#6d28d9","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#f9f5d7","ink":"#3c3836","accent":"#79740e"},"scheme":"light","ok":true,"text":10.529783804658694,"accent":4.416960303688944,"fixed":["10.5","4.4"],"problems":0,"tokens":{"base":"#f9f5d7","panel":"#eeeacd","raised":"#e4e0c5","pressed":"#cfcbb4","line":"#d3cfb7","ink":"#3c3836","dim":"#625e56","faint":"#9b9787","on-ink":"#f9f5d7","ink-pressed":"#625e56","hit":"#79740e","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#fbf1c7","ink":"#3c3836","accent":"#79740e"},"scheme":"light","ok":true,"text":10.219745507342939,"accent":4.28690760011291,"fixed":["10.2","4.3"],"problems":0,"tokens":{"base":"#fbf1c7","panel":"#f0e6be","raised":"#e6ddb7","pressed":"#d1c8a7","line":"#d5ccaa","ink":"#3c3836","dim":"#625d53","faint":"#9c957f","on-ink":"#fbf1c7","ink-pressed":"#625d53","hit":"#79740e","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#f2e5bc","ink":"#3c3836","accent":"#79740e"},"scheme":"light","ok":true,"text":9.226229093340676,"accent":3.870154260906661,"fixed":["9.2","3.9"],"problems":0,"tokens":{"base":"#f2e5bc","panel":"#e7dbb4","raised":"#ded2ad","pressed":"#cabf9f","line":"#cec2a1","ink":"#3c3836","dim":"#57524a","faint":"#978f79","on-ink":"#f2e5bc","ink-pressed":"#605b51","hit":"#79740e","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#fff5f6","ink":"#2a0f15","accent":"#be123c"},"scheme":"light","ok":true,"text":16.681065665889058,"accent":5.879240893526868,"fixed":["16.7","5.9"],"problems":0,"tokens":{"base":"#fff5f6","panel":"#f2e7e9","raised":"#e8dcdd","pressed":"#d0c2c5","line":"#d4c7c9","ink":"#2a0f15","dim":"#6a5459","faint":"#958286","on-ink":"#fff5f6","ink-pressed":"#553d42","hit":"#be123c","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#fdf4fb","ink":"#2a0f26","accent":"#a21caf"},"scheme":"light","ok":true,"text":16.32940109993985,"accent":5.873959249558476,"fixed":["16.3","5.9"],"problems":0,"tokens":{"base":"#fdf4fb","panel":"#f0e6ee","raised":"#e6dbe4","pressed":"#cfc2cc","line":"#d3c6d0","ink":"#2a0f26","dim":"#695466","faint":"#948291","on-ink":"#fdf4fb","ink-pressed":"#543d51","hit":"#a21caf","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#fbf3f7","ink":"#2b1020","accent":"#9d174d"},"scheme":"light","ok":true,"text":16.085245305483948,"accent":7.233452871539091,"fixed":["16.1","7.2"],"problems":0,"tokens":{"base":"#fbf3f7","panel":"#efe5ea","raised":"#e4dadf","pressed":"#cdc1c8","line":"#d1c6cc","ink":"#2b1020","dim":"#695461","faint":"#93828c","on-ink":"#fbf3f7","ink-pressed":"#553d4b","hit":"#9d174d","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#ffffff","ink":"#000000","accent":"#1d4ed8"},"scheme":"light","ok":true,"text":21,"accent":6.701618401398807,"fixed":["21.0","6.7"],"problems":0,"tokens":{"base":"#ffffff","panel":"#f0f0f0","raised":"#e3e3e3","pressed":"#c7c7c7","line":"#cccccc","ink":"#000000","dim":"#4d4d4d","faint":"#808080","on-ink":"#ffffff","ink-pressed":"#333333","hit":"#1d4ed8","on-hit":"#ffffff","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#777777","ink":"#888888","accent":"#7a7a7a"},"scheme":"dark","ok":false,"text":1.2632533688247014,"accent":1.0432576444355806,"fixed":["1.3","1.0"],"problems":2,"tokens":{"base":"#777777","panel":"#787878","raised":"#797979","pressed":"#7b7b7b","line":"#7a7a7a","ink":"#888888","dim":"#888888","faint":"#808080","on-ink":"#777777","ink-pressed":"#858585","hit":"#7a7a7a","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#ffffff","ink":"#18181b","accent":"#ffff00"},"scheme":"light","ok":false,"text":17.71676507806213,"accent":1.0738392309265699,"fixed":["17.7","1.1"],"problems":1,"tokens":{"base":"#ffffff","panel":"#f1f1f1","raised":"#e6e6e6","pressed":"#cccccd","line":"#d1d1d1","ink":"#18181b","dim":"#5d5d5f","faint":"#8c8c8d","on-ink":"#ffffff","ink-pressed":"#464649","hit":"#ffff00","on-hit":"#000000","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}},
{"theme":{"base":"#808080","ink":"#000000","accent":"#ffffff"},"scheme":"dark","ok":true,"text":5.317210002277984,"accent":3.9494396480491156,"fixed":["5.3","3.9"],"problems":0,"tokens":{"base":"#808080","panel":"#787878","raised":"#727272","pressed":"#646464","line":"#666666","ink":"#000000","dim":"#000000","faint":"#404040","on-ink":"#808080","ink-pressed":"#1a1a1a","hit":"#ffffff","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#0B1220","ink":"#E8EEFC","accent":"#5EEAD4"},"scheme":"dark","ok":true,"text":16.107780940748814,"accent":12.656602051628372,"fixed":["16.1","12.7"],"problems":0,"tokens":{"base":"#0B1220","panel":"#181f2d","raised":"#232a38","pressed":"#3c4250","line":"#373e4c","ink":"#E8EEFC","dim":"#a6acba","faint":"#7a808e","on-ink":"#0B1220","ink-pressed":"#bcc2d0","hit":"#5EEAD4","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#336699","ink":"#ffffff","accent":"#ffcc00"},"scheme":"dark","ok":true,"text":5.997786839657083,"accent":3.96686374391581,"fixed":["6.0","4.0"],"problems":0,"tokens":{"base":"#336699","panel":"#3f6f9f","raised":"#4977a4","pressed":"#6088af","line":"#5c85ad","ink":"#ffffff","dim":"#ffffff","faint":"#99b3cc","on-ink":"#336699","ink-pressed":"#d6e0eb","hit":"#ffcc00","on-hit":"#000000","miss":"#fbbf24","bad":"#f87171","bad-line":"#7f1d1d","bad-pressed":"#450a0a","scrim":"rgb(0 0 0 / 0.7)"}},
{"theme":{"base":"#f0f0f0","ink":"#606060","accent":"#00aa00"},"scheme":"light","ok":false,"text":5.518137596067878,"accent":2.7300210728986185,"fixed":["5.5","2.7"],"problems":1,"tokens":{"base":"#f0f0f0","panel":"#e7e7e7","raised":"#e0e0e0","pressed":"#d0d0d0","line":"#d3d3d3","ink":"#606060","dim":"#606060","faint":"#a8a8a8","on-ink":"#f0f0f0","ink-pressed":"#7d7d7d","hit":"#00aa00","on-hit":"#000000","miss":"#b45309","bad":"#b91c1c","bad-line":"#fca5a5","bad-pressed":"#fee2e2","scrim":"rgb(0 0 0 / 0.4)"}}
],
"settings": [{"row":null,"theme":"midnight","custom":null},{"row":{},"theme":"midnight","custom":null},{"row":{"theme":"custom"},"theme":"midnight","custom":null},{"row":{"theme":"custom","customTheme":{"base":"#102030","ink":"#f0f0f0","accent":"#ffaa00"}},"theme":"custom","custom":{"base":"#102030","ink":"#f0f0f0","accent":"#ffaa00"}},{"row":{"theme":"navy","customTheme":{"base":"#102030","ink":"#f0f0f0","accent":"#ffaa00"}},"theme":"navy","custom":{"base":"#102030","ink":"#f0f0f0","accent":"#ffaa00"}},{"row":{"theme":"system"},"theme":"system","custom":null},{"row":{"theme":"paper","deletedAt":5},"theme":"midnight","custom":null},{"row":{"theme":"contrast","unit":"kg"},"theme":"contrast","custom":null}],
"update": {"id":"settings","unit":"kg","countdown":3,"workoutView":"combined","customTheme":{"base":"#102030","ink":"#f0f0f0","accent":"#ffaa00"},"dirty":1,"theme":"plum"}
}
"""##
// END web theme cases
