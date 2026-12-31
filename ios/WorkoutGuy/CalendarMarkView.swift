import SwiftUI
import WorkoutDomain

/// A trained day's mark on the calendar. With no mark chosen it is the plain
/// dot the calendar always had, so existing screenshots keep matching.
struct CalendarMarkView: View {
    let mark: CalendarMark?
    /// The selected day sits on an ink fill: its mark follows the text color.
    var picked = false
    var dot: CGFloat = 5
    /// A fixed emoji size, for a row that keeps its height at every text size.
    var side: CGFloat?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.workoutTheme) private var theme

    @ScaledMetric(relativeTo: .title3) private var swatchSize = 20.0
    @ScaledMetric(relativeTo: .caption2) private var calendarSize = 11.0

    var body: some View {
        switch mark {
        case nil:
            Circle().frame(width: dot, height: dot)
        case .color(let name)?:
            if picked {
                Circle().frame(width: dot, height: dot)
            } else {
                Circle().fill(color(name)).frame(width: dot, height: dot)
            }
        case .emoji(let emoji)?:
            // Size the pictogram like a symbol. It must fit in one of seven
            // columns even when the surrounding text grows. Swatch buttons
            // announce the emoji and dates announce their workout count.
            let side = side ?? (dot > 5 ? swatchSize * 1.3 : min(calendarSize * 1.3, 32))
            Canvas { context, size in
                let glyph = Text(verbatim: emoji).font(.system(size: min(size.width, size.height) / 1.3))
                context.draw(glyph, at: CGPoint(x: size.width / 2, y: size.height / 2))
            }
            .frame(width: side, height: side)
        }
    }

    /// The --color-dot-* tokens in src/index.css, dark and paper.
    private func color(_ name: String) -> Color {
        if name == "accent" { return theme.hit }
        if name == "white" { return theme.ink }
        let dark: [String: Int] = [
            "red": 0xf87171, "orange": 0xfb923c, "yellow": 0xfacc15, "lime": 0xa3e635, "green": 0x4ade80,
            "teal": 0x2dd4bf, "blue": 0x60a5fa, "indigo": 0x818cf8, "purple": 0xa78bfa, "pink": 0xf472b6,
            "brown": 0xc8956a, "gray": 0xa3a3a3,
        ]
        let light: [String: Int] = [
            "red": 0xb91c1c, "orange": 0xc2410c, "yellow": 0xa16207, "lime": 0x4d7c0f, "green": 0x15803d,
            "teal": 0x0f766e, "blue": 0x1d4ed8, "indigo": 0x4338ca, "purple": 0x7e22ce, "pink": 0xbe185d,
            "brown": 0x8a5a2b, "gray": 0x57534e,
        ]
        guard let value = (scheme == .light ? light : dark)[name] else { return theme.ink }
        return Color(.sRGB, red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }
}

extension CalendarMark {
    /// What VoiceOver reads for a swatch (AccountSettingsCard DOT_NAME).
    var spokenName: String {
        switch self {
        case .color("accent"): "Theme accent dot"
        case .color("white"): "Text color dot"
        case .color(let name): name.prefix(1).uppercased() + String(name.dropFirst()) + " dot"
        case .emoji(let emoji): emoji
        }
    }

    var identifier: String {
        switch self {
        case .color(let name): "settings.mark.color.\(name)"
        case .emoji(let emoji):
            CalendarMark.presets.firstIndex(of: emoji).map { "settings.mark.emoji.\($0)" } ?? "settings.mark.emoji.custom"
        }
    }
}
