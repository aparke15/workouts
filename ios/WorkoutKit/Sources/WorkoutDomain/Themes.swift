import Foundation

// Themes from src/domain/theme.ts and the token blocks in src/index.css:
// one of the built-in token sets, "system" (Midnight or Paper by the
// phone's appearance) or "custom" (three colors, the rest derived here).
// Colors are 0xRRGGBB in sRGB. ios/scripts/themes.test.ts checks the
// table below against index.css and the derivation against the web.

public enum ThemeScheme: String, Sendable, Hashable, CaseIterable {
    case dark, light
}

public struct ThemeTokens: Sendable, Hashable {
    public var base, panel, raised, pressed, line: Int
    public var ink, dim, faint, onInk, inkPressed: Int
    public var hit, onHit, miss, bad, badLine, badPressed: Int
    /// Behind a sheet: a color and its opacity.
    public var scrim: Int
    public var scrimOpacity: Double

    public init(base: Int, panel: Int, raised: Int, pressed: Int, line: Int,
                ink: Int, dim: Int, faint: Int, onInk: Int, inkPressed: Int,
                hit: Int, onHit: Int, miss: Int, bad: Int, badLine: Int,
                badPressed: Int, scrim: Int, scrimOpacity: Double) {
        self.base = base; self.panel = panel; self.raised = raised; self.pressed = pressed; self.line = line
        self.ink = ink; self.dim = dim; self.faint = faint; self.onInk = onInk; self.inkPressed = inkPressed
        self.hit = hit; self.onHit = onHit; self.miss = miss; self.bad = bad; self.badLine = badLine
        self.badPressed = badPressed; self.scrim = scrim; self.scrimOpacity = scrimOpacity
    }
}

public struct BuiltInTheme: Sendable, Hashable, Identifiable {
    public let id: String
    /// The web's lowercase label, such as "high contrast".
    public let label: String
    public let scheme: ThemeScheme
    public let tokens: ThemeTokens

    /// "High contrast": native titles are sentence case.
    public var title: String { label.prefix(1).uppercased() + label.dropFirst() }

    public static func named(_ id: String) -> BuiltInTheme? { all.first { $0.id == id } }
    public static let midnight = named("midnight")!
    public static let paper = named("paper")!
}

/// The `theme` field of the account settings row.
public enum ThemeName: Sendable, Hashable {
    case system, builtIn(String), custom

    public static let `default` = ThemeName.builtIn("midnight")

    /// THEME_NAMES on the web, in its order.
    public static let all: [String] = ["system"] + BuiltInTheme.all.map(\.id) + ["custom"]

    public init?(rawValue: String) {
        switch rawValue {
        case "system": self = .system
        case "custom": self = .custom
        default:
            guard BuiltInTheme.named(rawValue) != nil else { return nil }
            self = .builtIn(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .system: "system"
        case .custom: "custom"
        case .builtIn(let id): id
        }
    }
}

/// Page background, text and accent. Everything else is derived.
public struct CustomTheme: Sendable, Hashable, Codable {
    public var base, ink, accent: Int

    public init(base: Int, ink: Int, accent: Int) {
        self.base = base & 0xffffff
        self.ink = ink & 0xffffff
        self.accent = accent & 0xffffff
    }

    /// customFrom: a built-in theme's colors as a starting point.
    public init(from theme: BuiltInTheme) {
        self.init(base: theme.tokens.base, ink: theme.tokens.ink, accent: theme.tokens.hit)
    }

    /// The stored object, or nil unless all three are #rrggbb (any case).
    public init?(_ value: RecordValue) {
        guard let base = ThemeColor.parse(value["base"].text), let ink = ThemeColor.parse(value["ink"].text),
              let accent = ThemeColor.parse(value["accent"].text) else { return nil }
        self.init(base: base, ink: ink, accent: accent)
    }

    /// Lowercase, as the web's color inputs write it.
    public var record: RecordValue {
        ["base": .string(ThemeColor.hex(base)), "ink": .string(ThemeColor.hex(ink)),
         "accent": .string(ThemeColor.hex(accent))]
    }

    public var scheme: ThemeScheme { ThemeColor.scheme(of: base) }
}

public enum ThemeColor {
    /// "#rrggbb" or "#RRGGBB" only, like isHex.
    public static func parse(_ text: String?) -> Int? {
        guard let text, text.utf8.count == 7, text.first == "#",
              text.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return Int(text.dropFirst(), radix: 16)
    }

    public static func hex(_ value: Int) -> String {
        let digits = String(value & 0xffffff, radix: 16)
        return "#" + String(repeating: "0", count: 6 - digits.count) + digits
    }

    static func channels(_ c: Int) -> [Double] { [Double((c >> 16) & 255), Double((c >> 8) & 255), Double(c & 255)] }

    static func pack(_ channels: [Double]) -> Int {
        // Math.round(Math.min(255, Math.max(0, c))): halves round up.
        channels.reduce(0) { $0 << 8 | Int((min(255, max(0, $1)) + 0.5).rounded(.down)) }
    }

    /// `a` moved `t` (0...1) of the way toward `b`.
    public static func mix(_ a: Int, _ b: Int, _ t: Double) -> Int {
        let (x, y) = (channels(a), channels(b))
        return pack((0..<3).map { x[$0] + (y[$0] - x[$0]) * t })
    }

    /// WCAG relative luminance.
    public static func luminance(_ c: Int) -> Double {
        let v = channels(c).map { value -> Double in
            let s = value / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
    }

    /// WCAG contrast ratio, 1 to 21.
    public static func contrast(_ a: Int, _ b: Int) -> Double {
        let (l1, l2) = (luminance(a), luminance(b))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// Black or white, whichever reads better on `c`.
    public static func textOn(_ c: Int) -> Int { contrast(c, 0x000000) >= contrast(c, 0xffffff) ? 0x000000 : 0xffffff }

    public static func scheme(of base: Int) -> ThemeScheme { luminance(base) > 0.4 ? .light : .dark }
}

/// Body text needs 4.5:1 against the page (WCAG AA); the accent, used for marks and charts, 3:1.
public struct ThemeCheck: Sendable, Hashable {
    public static let minText = 4.5
    public static let minAccent = 3.0

    public let text: Double
    public let accent: Double
    public let problems: [String]
    public var ok: Bool { problems.isEmpty }

    public init(_ theme: CustomTheme) {
        text = ThemeColor.contrast(theme.ink, theme.base)
        accent = ThemeColor.contrast(theme.accent, theme.base)
        var problems: [String] = []
        if text < Self.minText {
            let shown = Self.ratio(text)
            let detail = shown == Self.ratio(Self.minText) ? "just below 4.5:1" : "\(shown):1, needs 4.5:1"
            problems.append("Text is hard to read on that background (\(detail)).")
        }
        if accent < Self.minAccent {
            let shown = Self.ratio(accent)
            let detail = shown == Self.ratio(Self.minAccent) ? "just below 3:1" : "\(shown):1, needs 3:1"
            problems.append("The accent doesn’t stand out from the background (\(detail)).")
        }
        self.problems = problems
    }

    /// toFixed(1).
    public static func ratio(_ value: Double) -> String { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value) }

    public var summary: String {
        ok ? "Readable: text \(Self.ratio(text)):1, accent \(Self.ratio(accent)):1." : problems.joined(separator: " ")
    }
}

extension CustomTheme {
    public var check: ThemeCheck { ThemeCheck(self) }

    /// customTokens: every token worked out from the three colors.
    public var tokens: ThemeTokens {
        let light = scheme == .light
        func toward(_ n: Double) -> Int { ThemeColor.mix(base, ink, n) }
        // Secondary text: 70% of the way to the text color, or further if
        // that's not readable on cards.
        let raised = toward(0.11)
        var dimAt = 0.7
        while dimAt < 1 && ThemeColor.contrast(toward(dimAt), raised) < ThemeCheck.minText { dimAt = min(1, dimAt + 0.05) }
        return ThemeTokens(
            base: base, panel: toward(0.06), raised: raised, pressed: toward(0.22), line: toward(0.2),
            ink: ink, dim: toward(dimAt), faint: toward(0.5), onInk: base, inkPressed: ThemeColor.mix(ink, base, 0.2),
            hit: accent, onHit: ThemeColor.textOn(accent), miss: light ? 0xb45309 : 0xfbbf24,
            bad: light ? 0xb91c1c : 0xf87171, badLine: light ? 0xfca5a5 : 0x7f1d1d,
            badPressed: light ? 0xfee2e2 : 0x450a0a, scrim: 0x000000, scrimOpacity: light ? 0.4 : 0.7)
    }
}

/// The theme settings of an account, read as getAccountSettings does.
public struct ThemeSetting: Sendable, Hashable {
    public var name: ThemeName
    /// Kept when another theme is picked.
    public var custom: CustomTheme?

    public static let `default` = ThemeSetting(name: .default, custom: nil)

    public init(name: ThemeName, custom: CustomTheme?) {
        self.name = name
        self.custom = custom
    }

    /// A file can contain syntactically valid hex codes with no contrast.
    /// Keep them editable and use Midnight until the colors are readable.
    public var readable: Self {
        if name == .custom && custom?.check.ok != true { return Self(name: .default, custom: custom) }
        return self
    }

    /// A deleted or missing row is the default. A custom theme without
    /// colors falls back to the default, as does an unknown name.
    public init(row: RecordValue?) {
        guard let row, row.fields != nil, !row.has("deletedAt") else { self = .default; return }
        let custom = CustomTheme(row["customTheme"])
        var name = row["theme"].text.flatMap(ThemeName.init(rawValue:)) ?? .default
        if name == .custom && custom == nil { name = .default }
        self.init(name: name, custom: custom)
    }

    /// The built-in theme or "custom" shown under the phone's appearance.
    public func resolved(system: ThemeScheme) -> ResolvedTheme {
        switch name {
        case .custom:
            if let custom, custom.check.ok { return ResolvedTheme(id: "custom", scheme: custom.scheme, tokens: custom.tokens) }
            return ResolvedTheme(BuiltInTheme.midnight)
        case .system: return ResolvedTheme(system == .light ? BuiltInTheme.paper : BuiltInTheme.midnight)
        case .builtIn(let id): return ResolvedTheme(BuiltInTheme.named(id) ?? BuiltInTheme.midnight)
        }
    }
}

public struct ResolvedTheme: Sendable, Hashable {
    /// A built-in id or "custom".
    public let id: String
    public let scheme: ThemeScheme
    public let tokens: ThemeTokens

    public init(id: String, scheme: ThemeScheme, tokens: ThemeTokens) {
        self.id = id
        self.scheme = scheme
        self.tokens = tokens
    }

    public init(_ theme: BuiltInTheme) { self.init(id: theme.id, scheme: theme.scheme, tokens: theme.tokens) }
}

extension BuiltInTheme {
    /// BUILT_IN_THEMES order. Generated from src/index.css.
    public static let all: [BuiltInTheme] = [
        .init(id: "midnight", label: "midnight", scheme: .dark, tokens: ThemeTokens(
            base: 0x000000, panel: 0x171717, raised: 0x262626, pressed: 0x404040, line: 0x404040,
            ink: 0xfafafa, dim: 0xa3a3a3, faint: 0x737373, onInk: 0x000000, inkPressed: 0xd4d4d4,
            hit: 0xa3e635, onHit: 0x000000, miss: 0xfbbf24, bad: 0xf87171, badLine: 0x7f1d1d,
            badPressed: 0x450a0a, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "graphite", label: "graphite", scheme: .dark, tokens: ThemeTokens(
            base: 0x18181b, panel: 0x232327, raised: 0x2e2e33, pressed: 0x44444b, line: 0x3f3f46,
            ink: 0xf4f4f5, dim: 0xa1a1aa, faint: 0x71717a, onInk: 0x18181b, inkPressed: 0xd4d4d8,
            hit: 0xa3e635, onHit: 0x18181b, miss: 0xfbbf24, bad: 0xf87171, badLine: 0x7f1d1d,
            badPressed: 0x450a0a, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "navy", label: "navy", scheme: .dark, tokens: ThemeTokens(
            base: 0x0b1220, panel: 0x111b2e, raised: 0x1a2740, pressed: 0x2a3a58, line: 0x26354f,
            ink: 0xe8eefc, dim: 0x94a3c0, faint: 0x64748b, onInk: 0x0b1220, inkPressed: 0xc7d2ea,
            hit: 0x5eead4, onHit: 0x0b1220, miss: 0xfcd34d, bad: 0xf87171, badLine: 0x7f1d1d,
            badPressed: 0x450a0a, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "forest", label: "forest", scheme: .dark, tokens: ThemeTokens(
            base: 0x0b1510, panel: 0x18221d, raised: 0x232d28, pressed: 0x3b4640, line: 0x37413c,
            ink: 0xe7f3ec, dim: 0x9ca8a1, faint: 0x79847e, onInk: 0x0b1510, inkPressed: 0xbbc7c0,
            hit: 0x6ee7b7, onHit: 0x0b1510, miss: 0xfcd34d, bad: 0xfca5a5, badLine: 0x7f1d1d,
            badPressed: 0x450a0a, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "plum", label: "plum", scheme: .dark, tokens: ThemeTokens(
            base: 0x150c1d, panel: 0x22192a, raised: 0x2e2535, pressed: 0x463d4e, line: 0x423949,
            ink: 0xf4ecfb, dim: 0xa8a0b0, faint: 0x857c8c, onInk: 0x150c1d, inkPressed: 0xc7bfcf,
            hit: 0xf0abfc, onHit: 0x150c1d, miss: 0xfcd34d, bad: 0xfca5a5, badLine: 0x7f1d1d,
            badPressed: 0x450a0a, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "ember", label: "ember", scheme: .dark, tokens: ThemeTokens(
            base: 0x17100d, panel: 0x251d1a, raised: 0x302825, pressed: 0x49413d, line: 0x443c39,
            ink: 0xfaeee7, dim: 0xada39d, faint: 0x897f7a, onInk: 0x17100d, inkPressed: 0xcdc2bb,
            hit: 0xfb923c, onHit: 0x17100d, miss: 0xfde047, bad: 0xfca5a5, badLine: 0x7f1d1d,
            badPressed: 0x450a0a, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "espresso", label: "espresso", scheme: .dark, tokens: ThemeTokens(
            base: 0x1d2021, panel: 0x282828, raised: 0x32302f, pressed: 0x45403d, line: 0x504945,
            ink: 0xebdbb2, dim: 0xbdae93, faint: 0xa89984, onInk: 0x1d2021, inkPressed: 0xd5c4a1,
            hit: 0xb8bb26, onHit: 0x1d2021, miss: 0xfabd2f, bad: 0xff9a8a, badLine: 0x9d0006,
            badPressed: 0x4a1614, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "walnut", label: "walnut", scheme: .dark, tokens: ThemeTokens(
            base: 0x282828, panel: 0x32302f, raised: 0x3c3836, pressed: 0x504945, line: 0x504945,
            ink: 0xebdbb2, dim: 0xbdae93, faint: 0xa89984, onInk: 0x282828, inkPressed: 0xd5c4a1,
            hit: 0xb8bb26, onHit: 0x282828, miss: 0xfabd2f, bad: 0xff9a8a, badLine: 0x9d0006,
            badPressed: 0x4a1614, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "cocoa", label: "cocoa", scheme: .dark, tokens: ThemeTokens(
            base: 0x32302f, panel: 0x3c3836, raised: 0x45403d, pressed: 0x5a524c, line: 0x5a524c,
            ink: 0xebdbb2, dim: 0xbdae93, faint: 0xa89984, onInk: 0x32302f, inkPressed: 0xd5c4a1,
            hit: 0xb8bb26, onHit: 0x32302f, miss: 0xfabd2f, bad: 0xff9a8a, badLine: 0x9d0006,
            badPressed: 0x4a1614, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "wine", label: "wine", scheme: .dark, tokens: ThemeTokens(
            base: 0x2a0e1c, panel: 0x371b29, raised: 0x412633, pressed: 0x583e4b, line: 0x543a46,
            ink: 0xfbeaf0, dim: 0xb49fa8, faint: 0x937c86, onInk: 0x2a0e1c, inkPressed: 0xd1bec6,
            hit: 0xf9a8d4, onHit: 0x2a0e1c, miss: 0xfcd34d, bad: 0xffb4a8, badLine: 0x7f1d1d,
            badPressed: 0x450a0a, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "rosewood", label: "rosewood", scheme: .dark, tokens: ThemeTokens(
            base: 0x2b1411, panel: 0x37211e, raised: 0x422c29, pressed: 0x594441, line: 0x553f3c,
            ink: 0xfbecea, dim: 0xb4a3a0, faint: 0x93807e, onInk: 0x2b1411, inkPressed: 0xd1c1bf,
            hit: 0xfda4af, onHit: 0x2b1411, miss: 0xfcd34d, bad: 0xffb4a8, badLine: 0x7f1d1d,
            badPressed: 0x450a0a, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "cherry", label: "cherry", scheme: .dark, tokens: ThemeTokens(
            base: 0x260a10, panel: 0x33181d, raised: 0x3e2329, pressed: 0x563c41, line: 0x51383d,
            ink: 0xffeef0, dim: 0xb5a0a4, faint: 0x937c80, onInk: 0x260a10, inkPressed: 0xd4c0c3,
            hit: 0xfb7185, onHit: 0x260a10, miss: 0xfde047, bad: 0xffb4a8, badLine: 0x7f1d1d,
            badPressed: 0x450a0a, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "contrast", label: "high contrast", scheme: .dark, tokens: ThemeTokens(
            base: 0x000000, panel: 0x121212, raised: 0x242424, pressed: 0x383838, line: 0x737373,
            ink: 0xffffff, dim: 0xd9d9d9, faint: 0xb3b3b3, onInk: 0x000000, inkPressed: 0xcccccc,
            hit: 0x22d3ee, onHit: 0x000000, miss: 0xfde047, bad: 0xff8a8a, badLine: 0x7f1d1d,
            badPressed: 0x450a0a, scrim: 0x000000, scrimOpacity: 0.7)),
        .init(id: "paper", label: "paper", scheme: .light, tokens: ThemeTokens(
            base: 0xffffff, panel: 0xf4f4f5, raised: 0xe9e9ec, pressed: 0xd4d4d8, line: 0xd4d4d8,
            ink: 0x18181b, dim: 0x52525b, faint: 0x71717a, onInk: 0xffffff, inkPressed: 0x3f3f46,
            hit: 0x15803d, onHit: 0xffffff, miss: 0xb45309, bad: 0xb91c1c, badLine: 0xfca5a5,
            badPressed: 0xfee2e2, scrim: 0x000000, scrimOpacity: 0.4)),
        .init(id: "sand", label: "sand", scheme: .light, tokens: ThemeTokens(
            base: 0xfbf7f0, panel: 0xf3ecdf, raised: 0xeae0cf, pressed: 0xdccdb4, line: 0xdacbb2,
            ink: 0x292017, dim: 0x6b5a45, faint: 0x7d6b55, onInk: 0xfbf7f0, inkPressed: 0x4a3c2c,
            hit: 0x3f7d20, onHit: 0xffffff, miss: 0xb45309, bad: 0xb42318, badLine: 0xf1b4a8,
            badPressed: 0xfbe3dd, scrim: 0x292017, scrimOpacity: 0.4)),
        .init(id: "mist", label: "mist", scheme: .light, tokens: ThemeTokens(
            base: 0xf5f8fc, panel: 0xe9eff7, raised: 0xdde6f1, pressed: 0xc9d6e6, line: 0xc8d4e3,
            ink: 0x0f1a2b, dim: 0x4a5b74, faint: 0x64748b, onInk: 0xf5f8fc, inkPressed: 0x2c3a52,
            hit: 0x0f766e, onHit: 0xffffff, miss: 0xb45309, bad: 0xb91c1c, badLine: 0xfca5a5,
            badPressed: 0xfee2e2, scrim: 0x0f1a2b, scrimOpacity: 0.4)),
        .init(id: "sage", label: "sage", scheme: .light, tokens: ThemeTokens(
            base: 0xf4f7f2, panel: 0xe7eae5, raised: 0xdce0da, pressed: 0xc4c9c3, line: 0xc8cdc7,
            ink: 0x18241b, dim: 0x565f57, faint: 0x868e87, onInk: 0xf4f7f2, inkPressed: 0x444e46,
            hit: 0x2f6b3a, onHit: 0xffffff, miss: 0xa35200, bad: 0xb91c1c, badLine: 0xfca5a5,
            badPressed: 0xfee2e2, scrim: 0x18241b, scrimOpacity: 0.4)),
        .init(id: "blush", label: "blush", scheme: .light, tokens: ThemeTokens(
            base: 0xfff7f9, panel: 0xf2e9ec, raised: 0xe8dee0, pressed: 0xd0c5c8, line: 0xd5c9cc,
            ink: 0x2b1219, dim: 0x665258, faint: 0x958589, onInk: 0xfff7f9, inkPressed: 0x554046,
            hit: 0xbe185d, onHit: 0xffffff, miss: 0xb45309, bad: 0xb91c1c, badLine: 0xfca5a5,
            badPressed: 0xfee2e2, scrim: 0x2b1219, scrimOpacity: 0.4)),
        .init(id: "lilac", label: "lilac", scheme: .light, tokens: ThemeTokens(
            base: 0xf9f7fe, panel: 0xeceaf2, raised: 0xe1dee7, pressed: 0xc9c6d1, line: 0xcdcad5,
            ink: 0x1d1631, dim: 0x5b556a, faint: 0x8b8798, onInk: 0xf9f7fe, inkPressed: 0x49435a,
            hit: 0x6d28d9, onHit: 0xffffff, miss: 0xb45309, bad: 0xb91c1c, badLine: 0xfca5a5,
            badPressed: 0xfee2e2, scrim: 0x1d1631, scrimOpacity: 0.4)),
        .init(id: "cream", label: "cream", scheme: .light, tokens: ThemeTokens(
            base: 0xf9f5d7, panel: 0xf2e5bc, raised: 0xebdbb2, pressed: 0xd5c4a1, line: 0xd5c4a1,
            ink: 0x3c3836, dim: 0x5a524c, faint: 0x7c6f64, onInk: 0xf9f5d7, inkPressed: 0x504945,
            hit: 0x79740e, onHit: 0xffffff, miss: 0xaf3a03, bad: 0x9d0006, badLine: 0xe5a08f,
            badPressed: 0xf5d0c0, scrim: 0x3c3836, scrimOpacity: 0.4)),
        .init(id: "parchment", label: "parchment", scheme: .light, tokens: ThemeTokens(
            base: 0xfbf1c7, panel: 0xf2e5bc, raised: 0xebdbb2, pressed: 0xd5c4a1, line: 0xd5c4a1,
            ink: 0x3c3836, dim: 0x5a524c, faint: 0x7c6f64, onInk: 0xfbf1c7, inkPressed: 0x504945,
            hit: 0x79740e, onHit: 0xffffff, miss: 0xaf3a03, bad: 0x9d0006, badLine: 0xe5a08f,
            badPressed: 0xf5d0c0, scrim: 0x3c3836, scrimOpacity: 0.4)),
        .init(id: "wheat", label: "wheat", scheme: .light, tokens: ThemeTokens(
            base: 0xf2e5bc, panel: 0xebdbb2, raised: 0xe5d4a9, pressed: 0xd5c4a1, line: 0xd5c4a1,
            ink: 0x3c3836, dim: 0x5a524c, faint: 0x7c6f64, onInk: 0xf2e5bc, inkPressed: 0x504945,
            hit: 0x79740e, onHit: 0xffffff, miss: 0xaf3a03, bad: 0x9d0006, badLine: 0xe5a08f,
            badPressed: 0xf5d0c0, scrim: 0x3c3836, scrimOpacity: 0.4)),
        .init(id: "rose", label: "rose", scheme: .light, tokens: ThemeTokens(
            base: 0xfff5f6, panel: 0xf2e7e9, raised: 0xe8dcdd, pressed: 0xd0c2c5, line: 0xd4c7c9,
            ink: 0x2a0f15, dim: 0x664f54, faint: 0x958286, onInk: 0xfff5f6, inkPressed: 0x553d42,
            hit: 0xbe123c, onHit: 0xffffff, miss: 0xa35200, bad: 0x8f1414, badLine: 0xfca5a5,
            badPressed: 0xfee2e2, scrim: 0x2a0f15, scrimOpacity: 0.4)),
        .init(id: "petal", label: "petal", scheme: .light, tokens: ThemeTokens(
            base: 0xfdf4fb, panel: 0xf0e6ee, raised: 0xe6dbe4, pressed: 0xcfc2cc, line: 0xd3c6d0,
            ink: 0x2a0f26, dim: 0x654f62, faint: 0x948291, onInk: 0xfdf4fb, inkPressed: 0x543d51,
            hit: 0xa21caf, onHit: 0xffffff, miss: 0xa35200, bad: 0xb91c1c, badLine: 0xfca5a5,
            badPressed: 0xfee2e2, scrim: 0x2a0f26, scrimOpacity: 0.4)),
        .init(id: "peony", label: "peony", scheme: .light, tokens: ThemeTokens(
            base: 0xfbf3f7, panel: 0xefe5ea, raised: 0xe4dadf, pressed: 0xcdc1c8, line: 0xd1c6cc,
            ink: 0x2b1020, dim: 0x65505c, faint: 0x93828c, onInk: 0xfbf3f7, inkPressed: 0x553d4b,
            hit: 0x9d174d, onHit: 0xffffff, miss: 0xa35200, bad: 0xb91c1c, badLine: 0xfca5a5,
            badPressed: 0xfee2e2, scrim: 0x2b1020, scrimOpacity: 0.4)),
        .init(id: "daylight", label: "daylight", scheme: .light, tokens: ThemeTokens(
            base: 0xffffff, panel: 0xededed, raised: 0xdbdbdb, pressed: 0xc7c7c7, line: 0x8c8c8c,
            ink: 0x000000, dim: 0x262626, faint: 0x4d4d4d, onInk: 0xffffff, inkPressed: 0x333333,
            hit: 0x1d4ed8, onHit: 0xffffff, miss: 0x9a4a00, bad: 0xb00020, badLine: 0xfca5a5,
            badPressed: 0xfee2e2, scrim: 0x000000, scrimOpacity: 0.4)),
    ]
}
