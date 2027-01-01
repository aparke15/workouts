import SwiftUI
import WorkoutDomain
import WorkoutStore

// The theme picker and custom theme editor from AccountSettingsCard.tsx.
// A pick saves at once so the app behind the sheet shows it, and the
// sheet stays open to try another.

/// The Account entry point: one button that owns its sheet.
struct ThemeSettingsLink: View {
    @Environment(AppTheme.self) private var appTheme
    @Environment(\.workoutTheme) private var theme
    @State private var open = false

    var body: some View {
        Button("Theme", systemImage: "paintpalette") { open = true }
            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
            .accessibilityValue(appTheme.title)
            .accessibilityHint("Choose the app’s colors or make your own")
            .accessibilityIdentifier("account.theme")
            .sheet(isPresented: $open) {
                ThemeSettingsView().workoutSheet()
            }
    }
}

struct ThemeSettingsView: View {
    @Environment(AppTheme.self) private var appTheme
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.dismiss) private var dismiss
    /// Which kind the list shows. It opens on the kind in use.
    @State private var scheme: ThemeScheme?
    @State private var editing = false

    private var setting: ThemeSetting { appTheme.setting }

    private var inUse: ThemeScheme {
        switch setting.name {
        case .builtIn(let id): BuiltInTheme.named(id)?.scheme ?? .dark
        case .custom: setting.custom?.scheme ?? .dark
        case .system: .dark
        }
    }

    /// The saved colors, or the theme in use (Midnight for System).
    private var editorStart: CustomTheme {
        if let custom = setting.custom { return custom }
        if case .builtIn(let id) = setting.name, let start = BuiltInTheme.named(id) { return CustomTheme(from: start) }
        return CustomTheme(from: .midnight)
    }

    var body: some View {
        // A failed save can originate in the chooser or the pushed color editor.
        NavigationStack { chooser }
            .interactiveDismissDisabled(appTheme.saving)
            .modifier(ThemeAlerts(editing: $editing))
    }

    private var chooser: some View {
        let shown = scheme ?? inUse
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                current
                if appTheme.loadFailed {
                    Text("Couldn’t load your saved theme.").foregroundStyle(theme.bad)
                    Button("Try again") { Task { await appTheme.load(model) } }
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                        .accessibilityIdentifier("theme.reload")
                }
                WorkoutCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Choose a theme").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        let custom = setting.custom.flatMap { $0.check.ok ? ThemeOption.custom($0) : nil }
                        grid([ThemeOption.system] + (custom.map { [$0] } ?? []))
                        schemePicker(shown)
                        grid(BuiltInTheme.all.filter { $0.scheme == shown }.map(ThemeOption.builtIn))
                    }
                }
                WorkoutCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Your own theme").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        if setting.custom?.check.ok == false {
                            Text("Your saved colors are hard to read. Edit them to use your own theme again.")
                                .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("theme.custom.unreadable")
                        }
                        Text("Choose a background, text color and accent. You’ll see a preview as you edit.")
                            .foregroundStyle(theme.dim).fixedSize(horizontal: false, vertical: true)
                        Button(setting.custom == nil ? "Make your own theme" : "Edit your own theme",
                               systemImage: "paintbrush") { editing = true }
                            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                            .disabled(appTheme.saving || appTheme.review == nil)
                            .accessibilityIdentifier("theme.custom.edit")
                        Button("Use the default theme", systemImage: "arrow.uturn.backward") {
                            appTheme.change(.reset, model: model, announce: "Midnight theme")
                        }
                        .buttonStyle(WorkoutButtonStyle(variant: .ghost, readableWhenDisabled: true))
                        .disabled(setting.name == .default || appTheme.saving || appTheme.review == nil)
                        .accessibilityHint("Midnight. Your own colors stay saved.")
                        .accessibilityIdentifier("theme.reset")
                    }
                }
                Text(model.store?.isLocal == false ? "Saved in your account." : "Saved on this iPhone.").font(.footnote).foregroundStyle(theme.dim)
            }
            .padding()
        }
        .foregroundStyle(theme.ink)
        .background(theme.base)
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Theme").font(.headline).foregroundStyle(.themeInk).dynamicTypeSize(size)
                    .accessibilityAddTraits(.isHeader)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", systemImage: "checkmark") { dismiss() }
                    .labelStyle(.iconOnly).tint(theme.ink)
                    .disabled(appTheme.saving).accessibilityIdentifier("theme.done")
            }
        }
        .navigationDestination(isPresented: $editing) {
            CustomThemeEditor(initial: editorStart)
        }
        .task { await appTheme.load(model) }
        .onChange(of: setting.name) { scheme = nil }
    }

    private var current: some View {
        let subtitle = switch setting.name {
        case .system: "Follows your iPhone: Midnight or Paper"
        case .custom: "Your own colors"
        case .builtIn(let id): BuiltInTheme.named(id)?.scheme == .light ? "Light" : "Dark"
        }
        return WorkoutCard {
            HStack(spacing: 12) {
                ThemeOption.from(setting).swatch(large: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(appTheme.title).font(.headline)
                    Text(subtitle).font(.subheadline).foregroundStyle(theme.dim)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Current theme, \(appTheme.title)")
            .accessibilityValue(subtitle)
            .accessibilityIdentifier("theme.current")
        }
    }

    private func schemePicker(_ shown: ThemeScheme) -> some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ForEach(ThemeScheme.allCases, id: \.self) { kind in
                let count = BuiltInTheme.all.filter { $0.scheme == kind }.count
                Button(kind == .dark ? "Dark · \(count)" : "Light · \(count)") { scheme = kind }
                    .buttonStyle(WorkoutButtonStyle(variant: shown == kind ? .primary : .secondary, size: .small))
                    .accessibilityLabel(kind == .dark ? "Dark themes" : "Light themes")
                    .accessibilityValue("\(count)")
                    .accessibilityAddTraits(shown == kind ? .isSelected : [])
                    .accessibilityIdentifier("theme.scheme.\(kind.rawValue)")
            }
        }
    }

    private func grid(_ options: [ThemeOption]) -> some View {
        // Keep every option mounted in its original pair when Dynamic Type
        // changes the layout, so VoiceOver focus can follow the same button.
        let stacked = size >= .xxLarge
        let pair = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return VStack(spacing: 8) {
            ForEach(Array(stride(from: 0, to: options.count, by: 2)), id: \.self) { index in
                pair {
                    ForEach(options[index...].prefix(2)) { option in optionButton(option) }
                    if !stacked && index + 1 == options.count { Color.clear.frame(maxWidth: .infinity) }
                }
            }
        }
    }

    private func optionButton(_ option: ThemeOption) -> some View {
        let selected = option.name == setting.name
        let shape = RoundedRectangle(cornerRadius: 12)
        let choose = {
            appTheme.change(.choose(option.name), model: model, announce: "\(option.title) theme")
        }
        // Give the option name its own high-contrast surface, separate
        // from the sample colors. The swatch selects the same option.
        return HStack(spacing: 0) {
            option.swatch(large: false)
                .padding(.leading, 8)
                .padding(.trailing, 6)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
                .onTapGesture(perform: choose)
            Button(action: choose) {
                HStack(spacing: 6) {
                    Text(option.title).font(.subheadline.bold()).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if selected { Image(systemName: "checkmark").font(.footnote.bold()).accessibilityHidden(true) }
                }
                .padding(.trailing, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(theme.ink)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(option.title)
            .accessibilityValue(option.description)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("theme.option.\(option.id)")
        }
        .background(selected ? theme.raised : theme.base, in: shape)
        .overlay(shape.strokeBorder(selected ? theme.ink : theme.line, lineWidth: selected ? 2 : 1)
            .allowsHitTesting(false))
        .disabled(appTheme.saving || appTheme.review == nil)
    }
}

/// The failure, conflict and refusal alerts for any theme change.
private struct ThemeAlerts: ViewModifier {
    @Environment(AppTheme.self) private var appTheme
    @Environment(TrainingModel.self) private var model
    @Binding var editing: Bool

    func body(content: Content) -> some View {
        @Bindable var appTheme = appTheme
        content
            .alert("Couldn’t save theme", isPresented: Binding(
                get: { appTheme.failure != nil }, set: { if !$0 { appTheme.failure = nil } }
            ), presenting: appTheme.failure) { change in
                Button("Retry") {
                    appTheme.change(change, model: model) {
                        if case .custom = change { editing = false }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Nothing changed. Check your free space, then try again.")
            }
            .alert("Theme changed", isPresented: $appTheme.changedElsewhere) {
                Button("OK", role: .cancel) {}
            } message: { Text("Another change arrived first. Check the theme before choosing again.") }
            .alert("Couldn’t use that theme", isPresented: $appTheme.refused) {
                Button("OK", role: .cancel) {}
            } message: { Text("Nothing changed. Text and the accent must stay readable on the background.") }
    }
}

/// One choice in the list.
private enum ThemeOption: Identifiable {
    case system, custom(CustomTheme), builtIn(BuiltInTheme)

    static func from(_ setting: ThemeSetting) -> ThemeOption {
        switch setting.name {
        case .system: .system
        case .custom: setting.custom.map(ThemeOption.custom) ?? .builtIn(.midnight)
        case .builtIn(let id): .builtIn(BuiltInTheme.named(id) ?? .midnight)
        }
    }

    var id: String { name.rawValue }

    var name: ThemeName {
        switch self {
        case .system: .system
        case .custom: .custom
        case .builtIn(let theme): .builtIn(theme.id)
        }
    }

    var title: String {
        switch self {
        case .system: "System"
        case .custom: "Custom"
        case .builtIn(let theme): theme.title
        }
    }

    var description: String {
        switch self {
        case .system: "Follows your iPhone"
        case .custom(let theme): theme.scheme == .light ? "Your own colors, light" : "Your own colors, dark"
        case .builtIn(let theme): theme.scheme == .light ? "Light" : "Dark"
        }
    }

    @ViewBuilder func swatch(large: Bool) -> some View {
        switch self {
        case .system: SystemSwatch(large: large)
        case .custom(let theme): ThemeSwatch(tokens: theme.presentation.tokens, large: large)
        case .builtIn(let theme): ThemeSwatch(tokens: theme.tokens, large: large)
        }
    }
}

extension Color {
    init(themeRGB value: Int) {
        self.init(.sRGB, red: Double(value >> 16 & 255) / 255,
                  green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }

    /// The nearest sRGB value, for the color picker.
    var themeRGB: Int? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = UIColor(self).cgColor.converted(to: space, intent: .defaultIntent, options: nil),
              let parts = converted.components, parts.count >= 3 else { return nil }
        return parts.prefix(3).reduce(0) { $0 << 8 | Int((min(1, max(0, $1)) * 255).rounded()) }
    }
}

/// A theme in miniature: the page, a card with text, and the accent.
struct ThemeSwatch: View {
    let tokens: ThemeTokens
    var large = false
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 42
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 28
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        let scale: CGFloat = large ? 1.4 : 1
        HStack(spacing: 3) {
            Circle().fill(Color(themeRGB: tokens.ink)).padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(themeRGB: tokens.panel), in: .rect(cornerRadius: 3))
            Capsule().fill(Color(themeRGB: tokens.hit)).frame(width: 6 * scale)
        }
        .padding(3)
        .frame(width: width * scale, height: height * scale)
        .background(Color(themeRGB: tokens.base), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.line))
        .accessibilityHidden(true)
    }
}

/// "System": half Midnight, half Paper.
private struct SystemSwatch: View {
    var large = false
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 42
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 28
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        let scale: CGFloat = large ? 1.4 : 1
        HStack(spacing: 0) {
            ForEach([BuiltInTheme.midnight, .paper]) { half in
                HStack(spacing: 2) {
                    Image(systemName: "a.circle").font(.caption2.bold())
                    Capsule().fill(Color(themeRGB: half.tokens.hit)).frame(width: 4 * scale, height: 10 * scale)
                }
                .foregroundStyle(Color(themeRGB: half.tokens.ink))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(themeRGB: half.tokens.base))
            }
        }
        .frame(width: width * scale, height: height * scale)
        .clipShape(.rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(theme.line))
        .accessibilityHidden(true)
    }
}

/// Three colors. Text and the accent must stay readable.
struct CustomThemeEditor: View {
    let initial: CustomTheme
    @State private var draft: CustomTheme
    @State private var unfinished: Set<String> = []
    @FocusState private var focus: String?
    @Environment(AppTheme.self) private var appTheme
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    init(initial: CustomTheme) {
        self.initial = initial
        _draft = State(initialValue: initial)
    }

    var body: some View {
        let check = draft.check
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Your own theme").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                WorkoutCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Menu {
                            ForEach(BuiltInTheme.all) { start in
                                Button(start.title) { draft = CustomTheme(from: start) }
                            }
                        } label: {
                            Label("Start from a theme", systemImage: "swatchpalette")
                                .font(.body.bold())
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .tint(theme.ink)
                        .accessibilityIdentifier("theme.custom.start")
                        ThemeColorField(title: "Background", key: "base", value: $draft.base, unfinished: $unfinished, focus: $focus)
                        ThemeColorField(title: "Text", key: "ink", value: $draft.ink, unfinished: $unfinished, focus: $focus)
                        ThemeColorField(title: "Accent", key: "accent", value: $draft.accent, unfinished: $unfinished, focus: $focus)
                    }
                }
                // Colors that pass are previewed exactly as screens paint them
                // (ThemePresentation). Colors that fail cannot be saved, and
                // their preview only keeps its own text readable.
                let painted = draft.presentation
                ThemePreview(tokens: check.ok ? painted.tokens : draft.tokens)
                Text(check.summary + (check.ok
                    ? (painted.adjusted ? " Some shades are adjusted on screen so text stays readable." : "")
                    : (ThemePreview.adjustsInk(draft.tokens) ? " The preview uses higher-contrast text." : "")))
                    .font(check.ok ? .subheadline : .subheadline.bold())
                    .foregroundStyle(check.ok ? theme.dim : theme.bad)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("theme.custom.check")
                Button("Use this theme") {
                    focus = nil
                    appTheme.change(.custom(draft), model: model, announce: "Your own theme") { dismiss() }
                }
                .buttonStyle(WorkoutButtonStyle(variant: .primary, readableWhenDisabled: true))
                .disabled(!check.ok || !unfinished.isEmpty || appTheme.saving || appTheme.review == nil)
                .accessibilityIdentifier("theme.custom.use")
                Button("Reset colors") { draft = initial }
                    .buttonStyle(WorkoutButtonStyle(variant: .ghost, readableWhenDisabled: true))
                    .disabled(draft == initial)
                    .accessibilityHint("Back to the colors you started with")
                    .accessibilityIdentifier("theme.custom.reset")
            }
            .padding()
        }
        .foregroundStyle(theme.ink)
        .background(theme.base)
        .navigationBarTitleDisplayMode(.inline)
        .keyboardDone()
        .onChange(of: check.ok) {
            // Say so when the colors stop or start being readable.
            UIAccessibility.post(notification: .announcement, argument: check.summary)
        }
    }
}

/// One color: the system picker and its hex code.
private struct ThemeColorField: View {
    let title: String
    let key: String
    @Binding var value: Int
    @Binding var unfinished: Set<String>
    let focus: FocusState<String?>.Binding
    @State private var text = ""
    @Environment(\.workoutTheme) private var theme

    private var id: String { "theme.custom.\(key).hex" }

    var body: some View {
        let typed = Self.parse(text)
        VStack(alignment: .leading, spacing: 6) {
            ColorPicker(selection: Binding(
                get: { Color(themeRGB: value) },
                set: { if let rgb = $0.themeRGB { value = rgb } }
            ), supportsOpacity: false) {
                Text(title).font(.body.bold())
            }
            .frame(minHeight: 44)
            .accessibilityValue(ThemeColor.hex(value))
            .accessibilityIdentifier("theme.custom.\(key)")
            WorkoutField(label: "\(title) hex code", id: id, prompt: ThemeColor.hex(value), text: $text, focus: focus)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if typed == nil && unfinished.contains(key) {
                Text("Enter six hex digits, like #1a2b3c. Until then it stays \(ThemeColor.hex(value)).")
                    .font(.footnote).foregroundStyle(theme.bad)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(id).problem")
            }
        }
        .onAppear { text = ThemeColor.hex(value) }
        .onChange(of: text) { _, new in
            if let rgb = Self.parse(new) {
                unfinished.remove(key)
                if rgb != value { value = rgb }
            } else {
                unfinished.insert(key)
            }
        }
        .onChange(of: value) { _, new in
            if Self.parse(text) != new { text = ThemeColor.hex(new) }
        }
        .onChange(of: focus.wrappedValue) { old, new in
            // Leaving an unfinished code shows the color still in use.
            if old == id, new != id, Self.parse(text) == nil { text = ThemeColor.hex(value) }
        }
    }

    /// "1A2B3C", "#1a2b3c" or with spaces around.
    static func parse(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return ThemeColor.parse(trimmed.hasPrefix("#") ? trimmed : "#" + trimmed)
    }
}

/// What it looks like: a card, secondary text, a button and a goal hit.
private struct ThemePreview: View {
    let tokens: ThemeTokens

    static func adjustsInk(_ tokens: ThemeTokens) -> Bool {
        [tokens.ink, tokens.dim].contains { ThemeColor.contrast($0, tokens.panel) < ThemeCheck.minText }
    }

    private func previewText(_ ink: Int) -> Color {
        let readable = ThemeColor.contrast(ink, tokens.panel) >= ThemeCheck.minText
        return Color(themeRGB: readable ? ink : ThemeColor.textOn(tokens.panel))
    }

    var body: some View {
        let card = RoundedRectangle(cornerRadius: 12)
        VStack(alignment: .leading, spacing: 4) {
            Text("strength a").font(.headline)
            Text("strength · 6 exercises").font(.subheadline).foregroundStyle(previewText(tokens.dim))
            HStack(spacing: 8) {
                Text("Start").font(.subheadline.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                    .foregroundStyle(Color(themeRGB: ThemeColor.contrast(tokens.onInk, tokens.ink) >= ThemeCheck.minText
                                                ? tokens.onInk : ThemeColor.textOn(tokens.ink)))
                    .background(Color(themeRGB: tokens.ink), in: .rect(cornerRadius: 6))
                Text("✓ Done").font(.subheadline.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                    .foregroundStyle(Color(themeRGB: tokens.onHit))
                    .background(Color(themeRGB: tokens.hit), in: .rect(cornerRadius: 6))
            }
            .padding(.top, 4)
        }
        .foregroundStyle(previewText(tokens.ink))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(themeRGB: tokens.panel), in: card)
        .overlay(card.strokeBorder(Color(themeRGB: tokens.line)))
        .padding(12)
        .background(Color(themeRGB: tokens.base), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preview")
        .accessibilityValue("A card reading strength a, with Start and Done buttons")
        .accessibilityIdentifier("theme.custom.preview")
    }
}
