import Foundation

// How the phone paints a theme (#123). The saved three colors and the web's
// tokens (Themes.swift) stay exactly as they are. The web checks the text
// and the accent against the page only, so a few pairs are worked out here:
// text on cards, the accent and status colors on cards, and the colors
// handed to system controls. Every built-in theme passes unchanged.
// ios/scripts/theme-presentation.test.ts replays this math on the desktop.

public struct ThemePresentation: Sendable, Hashable {
    /// Body and status text (WCAG AA).
    public static let minText = 4.5
    /// Bold labels, icons and chart marks.
    public static let minMark = 3.0
    /// A switch's white knob on its on color. Built-in accents measure 1.48 or more.
    public static let minKnob = 1.3
    /// Sheets, alerts and menus drawn by the system on its own greys.
    public static let systemSurface: [ThemeScheme: Int] = [.dark: 0x2c2c2e, .light: 0xf2f2f7]
    /// The calendar fill when no shade of the accent works.
    public static let neutralFill: [ThemeScheme: Int] = [.dark: 0x8e8e93, .light: 0x636366]

    /// The tokens to paint with.
    public let tokens: ThemeTokens
    /// The accent and the warning color as normal-sized text on the page and on cards.
    /// `tokens.hit` and `tokens.miss` are for fills, icons, chart marks and large labels.
    public let hitText: Int
    public let missText: Int
    /// The on color of a switch.
    public let switchOn: Int
    /// The calendar's tint. The system draws white text on it for the chosen
    /// day, and draws it as bold text and arrows on its own grey.
    public let filled: Int
    /// The tint of alerts and menus.
    public let systemTint: Int
    /// Secondary text on the system's rounded fields, whose fill can differ from the page.
    public let systemPrompt: Int
    /// Whether any token differs from the web's.
    public let adjusted: Bool

    public init(_ source: ThemeTokens, scheme: ThemeScheme) {
        var t = source
        let contrast = ThemeColor.contrast

        // Cards step from the page toward the text color, which costs the
        // text contrast. Shorten the steps until text on a card reads.
        func card(_ step: Double, _ scale: Int) -> Int {
            ThemeColor.mix(source.base, source.ink, step * Double(scale) / 10)
        }
        func unreadable(_ panel: Int, _ raised: Int) -> Bool {
            contrast(source.ink, panel) < Self.minText || contrast(source.ink, raised) < Self.minText
        }
        if unreadable(source.panel, source.raised) {
            var scale = 10
            repeat { scale -= 1 } while scale > 0 && unreadable(card(0.06, scale), card(0.11, scale))
            t.panel = card(0.06, scale)
            t.raised = card(0.11, scale)
            t.pressed = card(0.22, scale)
        }

        // Secondary text is a mix of two hues, so passing on one surface
        // does not prove the others. Move it toward the text color.
        let text = [(t.base, Self.minText), (t.panel, Self.minText), (t.raised, Self.minText)]
        if !Self.passes(t.dim, text) {
            t.dim = Self.stepped(t.dim, toward: t.ink) { Self.passes($0, text) } ?? t.ink
        }

        // A pressed primary button keeps its bold label readable.
        func pressedInk(_ scale: Int) -> Int { ThemeColor.mix(source.ink, source.base, 0.2 * Double(scale) / 10) }
        if contrast(t.onInk, t.inkPressed) < Self.minMark {
            var scale = 10
            repeat { scale -= 1 } while scale > 0 && contrast(t.onInk, pressedInk(scale)) < Self.minMark
            t.inkPressed = pressedInk(scale)
        }

        // The accent and the warning color as a fill, icon, chart mark or large label.
        let marks = [(t.base, Self.minMark), (t.panel, Self.minMark), (t.raised, Self.minMark)]
        if !Self.passes(t.hit, marks) {
            t.hit = Self.stepped(t.hit, toward: t.ink) { Self.passes($0, marks) } ?? t.ink
            t.onHit = ThemeColor.textOn(t.hit)
        }
        if !Self.passes(t.miss, marks) {
            t.miss = Self.stepped(t.miss, toward: t.ink) { Self.passes($0, marks) } ?? t.ink
        }

        // Errors and delete buttons are text. Mid-tone pages can leave no
        // readable red, and then the words and icons carry the meaning.
        if !Self.passes(t.bad, text) {
            t.bad = Self.stepped(t.bad, toward: t.ink) { Self.passes($0, text) } ?? t.ink
        }
        if contrast(t.bad, t.badPressed) < Self.minMark { t.badPressed = t.pressed }

        tokens = t
        adjusted = t != source
        let page = [(t.base, Self.minText), (t.panel, Self.minText)]
        hitText = Self.stepped(t.hit, toward: t.ink) { Self.passes($0, page) } ?? t.ink
        missText = Self.stepped(t.miss, toward: t.ink) { Self.passes($0, page) } ?? t.ink
        switchOn = Self.stepped(t.hit, toward: 0x000000) { contrast($0, 0xffffff) >= Self.minKnob } ?? t.hit
        let surface = Self.systemSurface[scheme] ?? 0x2c2c2e
        let fill = [(0xffffff, Self.minMark), (surface, Self.minMark)]
        filled = Self.stepped(t.hit, toward: 0x000000) { Self.passes($0, fill) }
            ?? Self.stepped(t.hit, toward: 0xffffff) { Self.passes($0, fill) }
            ?? Self.neutralFill[scheme] ?? 0x8e8e93
        let tint = contrast(t.ink, surface) >= Self.minText ? t.ink : ThemeColor.textOn(surface)
        systemTint = tint
        systemPrompt = Self.stepped(t.dim, toward: tint) { contrast($0, surface) >= Self.minText } ?? tint
    }

    static func passes(_ color: Int, _ surfaces: [(Int, Double)]) -> Bool {
        surfaces.allSatisfy { ThemeColor.contrast(color, $0.0) >= $0.1 }
    }

    /// `color` moved toward `pole` a tenth at a time until it passes.
    static func stepped(_ color: Int, toward pole: Int, until readable: (Int) -> Bool) -> Int? {
        for step in 0...10 {
            let next = ThemeColor.mix(color, pole, Double(step) / 10)
            if readable(next) { return next }
        }
        return nil
    }
}

extension ResolvedTheme {
    public var presentation: ThemePresentation { ThemePresentation(tokens, scheme: scheme) }
}

extension CustomTheme {
    /// The tokens the phone paints for these colors.
    public var presentation: ThemePresentation { ThemePresentation(tokens, scheme: scheme) }
}
