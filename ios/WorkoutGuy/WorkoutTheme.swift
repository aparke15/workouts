import SwiftUI
import WorkoutDomain

// Semantic pairs from src/index.css (@theme and paper). Resolve inside the
// current presentation so sheets and previews can choose their own appearance.
struct WorkoutTheme {
    let base, panel, raised, pressed, line: Color
    let ink, dim, faint, onInk, inkPressed: Color
    let hit, onHit, miss, bad, badLine, badPressed, scrim: Color
    /// Colors worked out for the phone (ThemePresentation). Without them the token is used.
    var roles: Roles? = nil

    struct Roles {
        let hitText, missText, switchOn, filled, systemTint, systemPrompt: Color
    }

    /// The accent and the warning color as normal-sized text. `hit` and `miss`
    /// are for fills, icons, chart marks and large labels.
    var hitText: Color { roles?.hitText ?? hit }
    var missText: Color { roles?.missText ?? miss }
    /// The on color of a switch, which keeps its white knob visible.
    var switchOn: Color { roles?.switchOn ?? hit }
    /// A fill the system draws white text on, such as a chosen calendar day.
    var filled: Color { roles?.filled ?? dim }
    /// The tint of alerts and menus, which the system draws on its own greys.
    var systemTint: Color { roles?.systemTint ?? ink }
    var systemPrompt: Color { roles?.systemPrompt ?? dim }

    static let midnight = WorkoutTheme(
        base: rgb(0x000000), panel: rgb(0x171717), raised: rgb(0x262626),
        pressed: rgb(0x404040), line: rgb(0x404040),
        ink: rgb(0xfafafa), dim: rgb(0xa3a3a3), faint: rgb(0x737373),
        onInk: rgb(0x000000), inkPressed: rgb(0xd4d4d4),
        hit: rgb(0xa3e635), onHit: rgb(0x000000), miss: rgb(0xfbbf24),
        bad: rgb(0xf87171), badLine: rgb(0x7f1d1d), badPressed: rgb(0x450a0a),
        scrim: .black.opacity(0.7)).painted(ResolvedTheme(.midnight).presentation)

    static let paper = WorkoutTheme(
        base: rgb(0xffffff), panel: rgb(0xf4f4f5), raised: rgb(0xe9e9ec),
        pressed: rgb(0xd4d4d8), line: rgb(0xd4d4d8),
        ink: rgb(0x18181b), dim: rgb(0x52525b), faint: rgb(0x71717a),
        onInk: rgb(0xffffff), inkPressed: rgb(0x3f3f46),
        hit: rgb(0x15803d), onHit: rgb(0xffffff), miss: rgb(0xb45309),
        bad: rgb(0xb91c1c), badLine: rgb(0xfca5a5), badPressed: rgb(0xfee2e2),
        scrim: .black.opacity(0.4)).painted(ResolvedTheme(.paper).presentation)

    static func rgb(_ value: Int) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }

    /// The same tokens with the worked-out colors added.
    func painted(_ shown: ThemePresentation) -> WorkoutTheme {
        var theme = self
        theme.roles = Roles(hitText: Self.rgb(shown.hitText), missText: Self.rgb(shown.missText),
                            switchOn: Self.rgb(shown.switchOn), filled: Self.rgb(shown.filled),
                            systemTint: Self.rgb(shown.systemTint), systemPrompt: Self.rgb(shown.systemPrompt))
        return theme
    }
}

extension EnvironmentValues {
    /// The account's chosen theme (AppTheme.swift). Without one, as for
    /// "system", previews and pinned visual captures, follow the appearance.
    @Entry var workoutThemeOverride: WorkoutTheme? = nil
    var workoutTheme: WorkoutTheme { workoutThemeOverride ?? (colorScheme == .light ? .paper : .midnight) }
}

struct WorkoutButtonStyle: ButtonStyle {
    enum Variant { case primary, hit, secondary, ghost, danger }
    enum Size { case small, medium, large }
    let variant: Variant
    var size: Size = .medium
    var expand = true
    var readableWhenDisabled = false
    @Environment(\.workoutTheme) private var theme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let colors: (fill: Color, text: Color, border: Color) = switch variant {
        case .primary: (pressed ? theme.inkPressed : theme.ink, theme.onInk, .clear)
        case .hit: (theme.hit, theme.onHit, .clear)
        case .secondary: (pressed ? theme.pressed : theme.raised, theme.ink, theme.line)
        case .ghost: (pressed ? theme.raised : .clear, theme.ink, .clear)
        case .danger: (pressed ? theme.badPressed : theme.raised, theme.bad, theme.badLine)
        }
        let shape = RoundedRectangle(cornerRadius: 12)
        configuration.label
            .font(size == .large ? .title3.bold() : size == .small ? .subheadline.bold() : .body.bold())
            .foregroundStyle(!enabled && readableWhenDisabled ? theme.dim : colors.text)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, size == .small ? 8 : 12)
            .padding(.vertical, 6)
            .frame(minWidth: 44, maxWidth: expand ? .infinity : nil,
                   minHeight: size == .large ? 64 : size == .medium ? 48 : 45, alignment: .center)
            .background(!enabled && readableWhenDisabled ? theme.base : colors.fill, in: shape)
            .overlay(shape.strokeBorder(colors.border))
            .contentShape(Rectangle())
            .opacity(enabled ? (pressed && variant == .hit ? 0.85 : 1) : (readableWhenDisabled ? 1 : 0.4))
    }
}

struct WorkoutCard<Content: View>: View {
    var active = false
    @ViewBuilder let content: Content
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .foregroundStyle(theme.ink)
            .background(theme.panel, in: shape)
            .overlay(shape.strokeBorder(active ? theme.ink : theme.line, lineWidth: active ? 2 : 1))
    }
}

struct WorkoutDayHeader<Actions: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let actions: Actions
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                             : AnyLayout(HStackLayout(spacing: 6))
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            layout {
                Text(subtitle).foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) { actions }
            }
        }
    }
}
