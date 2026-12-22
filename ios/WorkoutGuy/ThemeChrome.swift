import SwiftUI
import UIKit

// The theme on system controls (#123). The semantic colors live in
// WorkoutTheme. This file carries them to the parts SwiftUI draws itself:
// tint, switches, forms and lists, section headings and the window's tint
// for alerts and menus. ios/docs/ui-polish.md lists what each screen uses.

/// A theme color as a style, for views that keep no `theme` of their own.
/// It resolves where it is drawn, so it follows a theme change in an open sheet.
struct WorkoutThemeStyle: ShapeStyle {
    enum Role { case ink, dim, hit, hitText, miss, missText, bad, onInk, base, panel, raised, line }
    let role: Role

    func resolve(in environment: EnvironmentValues) -> Color {
        let theme = environment.workoutTheme
        switch role {
        case .ink: return theme.ink
        case .dim: return theme.dim
        case .hit: return theme.hit
        case .hitText: return theme.hitText
        case .miss: return theme.miss
        case .missText: return theme.missText
        case .bad: return theme.bad
        case .onInk: return theme.onInk
        case .base: return theme.base
        case .panel: return theme.panel
        case .raised: return theme.raised
        case .line: return theme.line
        }
    }
}

extension ShapeStyle where Self == WorkoutThemeStyle {
    /// Primary text.
    static var themeInk: WorkoutThemeStyle { WorkoutThemeStyle(role: .ink) }
    /// Secondary text, in place of the system's `.secondary`.
    static var themeDim: WorkoutThemeStyle { WorkoutThemeStyle(role: .dim) }
    /// The accent as a fill, icon, chart mark or large label.
    static var themeHit: WorkoutThemeStyle { WorkoutThemeStyle(role: .hit) }
    /// The accent as normal-sized text.
    static var themeHitText: WorkoutThemeStyle { WorkoutThemeStyle(role: .hitText) }
    /// The warning color as an icon or large label.
    static var themeMiss: WorkoutThemeStyle { WorkoutThemeStyle(role: .miss) }
    /// The warning color as normal-sized text.
    static var themeMissText: WorkoutThemeStyle { WorkoutThemeStyle(role: .missText) }
    /// Errors and destructive actions, in place of the system's `.red`.
    static var themeBad: WorkoutThemeStyle { WorkoutThemeStyle(role: .bad) }
    /// Text on a primary fill.
    static var themeOnInk: WorkoutThemeStyle { WorkoutThemeStyle(role: .onInk) }
    static var themeBase: WorkoutThemeStyle { WorkoutThemeStyle(role: .base) }
    static var themePanel: WorkoutThemeStyle { WorkoutThemeStyle(role: .panel) }
    static var themeRaised: WorkoutThemeStyle { WorkoutThemeStyle(role: .raised) }
    static var themeLine: WorkoutThemeStyle { WorkoutThemeStyle(role: .line) }
}

/// A switch in the theme's accent, darkened only as far as its white knob needs.
struct WorkoutSwitchStyle: ToggleStyle {
    @Environment(\.workoutTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).tint(theme.switchOn)
    }
}

/// Text, tint and switches for everything inside. Sheets and covers inherit
/// it from the screen that presents them. Themed forms apply it again so a
/// form reads correctly wherever it is shown.
struct WorkoutChrome: ViewModifier {
    /// Also tint the window, which is what alerts, dialogs and menus follow.
    var window = false
    @Environment(\.workoutTheme) private var theme

    @ViewBuilder func body(content: Content) -> some View {
        let styled = content
            .tint(theme.ink)
            .foregroundStyle(theme.ink)
            .toggleStyle(WorkoutSwitchStyle())
        if window {
            styled.onChange(of: theme.systemTint, initial: true) { _, tint in Self.tintWindows(tint) }
        } else {
            styled
        }
    }

    @MainActor private static func tintWindows(_ tint: Color) {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.tintColor = UIColor(tint) }
        }
    }
}

/// The page and controls of a system form or list.
struct WorkoutListSurface: ViewModifier {
    @Environment(\.workoutTheme) private var theme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(theme.base)
            // In a sheet, no system grey shows around the form.
            .presentationBackground(theme.base)
            .workoutChrome()
            .themeProbe("theme.probe.surface")
    }
}

extension View {
    func workoutChrome(window: Bool = false) -> some View { modifier(WorkoutChrome(window: window)) }

    /// The theme's page behind a system form or list, and its controls inside.
    func workoutListSurface() -> some View { modifier(WorkoutListSurface()) }

    func workoutDateTint() -> some View { modifier(WorkoutDateTint()) }

    func workoutSystemSurface() -> some View { modifier(WorkoutSystemSurface()) }

    /// A sheet's own page color, so no system grey shows around its content.
    func workoutSheet() -> some View { modifier(WorkoutSheetSurface()) }
}

/// The calendar's tint. The system draws white text on it for a chosen day
/// and draws it as text on its own grey, so neither the text color nor the
/// accent is safe as it stands.
struct WorkoutDateTint: ViewModifier {
    @Environment(\.workoutTheme) private var theme

    func body(content: Content) -> some View { content.tint(theme.filled) }
}

/// Text and tint for a control the system draws on its own grey: a rounded
/// text field or a button on the keyboard's bar. A mid-tone page with black
/// text still gets the system's dark controls, where black text and a black
/// caret would vanish. The control itself, its size and its taps stay native.
struct WorkoutSystemSurface: ViewModifier {
    @Environment(\.workoutTheme) private var theme

    func body(content: Content) -> some View {
        content.foregroundStyle(theme.systemTint).tint(theme.systemTint)
    }
}

struct WorkoutSheetSurface: ViewModifier {
    @Environment(\.workoutTheme) private var theme

    func body(content: Content) -> some View {
        content.workoutChrome().presentationBackground(theme.base).themeProbe("theme.probe.sheet")
    }
}

/// A system form painted with the theme: page, rows, separators and controls.
/// A row that sets its own background keeps it.
struct ThemedForm<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        Form {
            Group { content }.listRowBackground(theme.panel).listRowSeparatorTint(theme.line)
        }
        .workoutListSurface()
    }
}

/// A system list painted with the theme, for lists that keep system rows.
struct ThemedList<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        List {
            Group { content }.listRowBackground(theme.panel).listRowSeparatorTint(theme.line)
        }
        .workoutListSurface()
    }
}

/// A form section whose heading uses the theme's secondary text. The
/// system's own heading grey is unreadable on some light themes.
struct ThemedSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Section {
            content
        } header: {
            Text(title).foregroundStyle(.themeDim)
        }
    }
}

#if DEBUG
/// Lets a UI test read the colors a screen or sheet is painted with, as hex
/// in an accessibility value. A test cannot see colors any other way, and a
/// sheet that kept the old theme would otherwise pass every journey.
private struct ThemeProbe: ViewModifier {
    let id: String
    @Environment(\.self) private var environment

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel("Theme colors")
                .accessibilityValue(Self.value(environment))
                .accessibilityIdentifier(id)
        }
    }

    static func value(_ environment: EnvironmentValues) -> String {
        let theme = environment.workoutTheme
        func hex(_ color: Color) -> String {
            let resolved = color.resolve(in: environment)
            func part(_ value: Float) -> Int { Int((max(0, min(1, value)) * 255).rounded()) }
            return String(format: "#%02x%02x%02x", part(resolved.red), part(resolved.green), part(resolved.blue))
        }
        let pairs = [("base", theme.base), ("panel", theme.panel), ("ink", theme.ink), ("dim", theme.dim),
                     ("accent", theme.hit), ("error", theme.bad), ("accentText", theme.hitText),
                     ("switch", theme.switchOn), ("system", theme.systemTint), ("prompt", theme.systemPrompt)]
        return pairs.map { "\($0.0) \(hex($0.1))" }.joined(separator: " ")
    }
}
#endif

extension View {
    /// A hidden element that reports the theme painted here (launch argument -themeProbe, Debug only).
    @ViewBuilder func themeProbe(_ id: String) -> some View {
        #if DEBUG
        if ThemeDebug.probing { modifier(ThemeProbe(id: id)) } else { self }
        #else
        self
        #endif
    }
}
