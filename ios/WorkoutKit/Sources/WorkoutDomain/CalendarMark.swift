import Foundation

/// How a trained day is marked on the calendar (src/domain/types.ts
/// CalendarMark, validated by src/domain/checks.ts calendarMark).
public enum CalendarMark: Sendable, Hashable {
    case color(String)
    case emoji(String)

    /// MARK_COLORS, in the web's order. "accent" follows the theme.
    public static let colors = [
        "accent", "red", "orange", "yellow", "lime", "green", "teal", "blue", "indigo", "purple", "pink", "brown",
        "gray", "white",
    ]

    /// The account card's preset emoji (AccountSettingsCard.tsx).
    public static let presets = ["💪", "🔥", "✅", "⭐", "🏋️", "🏃"]

    /// The web's account default.
    public static let standard = CalendarMark.color("accent")

    /// isMarkEmoji: one pictograph with its modifiers and joins, at most 16 UTF-16 units.
    public static func isEmoji(_ text: String) -> Bool {
        CalendarMark.emoji(text).value.validMark
    }

    /// Nil for anything the settings validator would refuse.
    public init?(_ value: RecordValue) {
        guard value.validMark, let kind = value["kind"].text else { return nil }
        if kind == "color", let color = value["color"].text {
            self = .color(color)
        } else if kind == "emoji", let emoji = value["emoji"].text {
            self = .emoji(emoji)
        } else {
            return nil
        }
    }

    public var value: RecordValue {
        switch self {
        case .color(let color): ["kind": "color", "color": .string(color)]
        case .emoji(let emoji): ["kind": "emoji", "emoji": .string(emoji)]
        }
    }
}
