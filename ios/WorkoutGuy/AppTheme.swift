import SwiftUI
import WorkoutDomain
import WorkoutStore

// Puts the account's theme on the app (src/ui/theme.ts). The settings row
// is the source of truth. A small cache beside the database paints the
// last theme before the database opens, like the web's localStorage copy.

extension WorkoutTheme {
    /// The tokens the phone paints (ThemePresentation): the web's, with the
    /// pairs the web never checks made readable.
    init(_ shown: ThemePresentation) {
        let tokens = shown.tokens
        let color = WorkoutTheme.rgb
        self.init(base: color(tokens.base), panel: color(tokens.panel), raised: color(tokens.raised),
                  pressed: color(tokens.pressed), line: color(tokens.line),
                  ink: color(tokens.ink), dim: color(tokens.dim), faint: color(tokens.faint),
                  onInk: color(tokens.onInk), inkPressed: color(tokens.inkPressed),
                  hit: color(tokens.hit), onHit: color(tokens.onHit), miss: color(tokens.miss),
                  bad: color(tokens.bad), badLine: color(tokens.badLine), badPressed: color(tokens.badPressed),
                  scrim: color(tokens.scrim).opacity(tokens.scrimOpacity))
        self = painted(shown)
    }

    /// Midnight and Paper keep their exact existing values.
    init(_ theme: ResolvedTheme) {
        switch theme.id {
        case "midnight": self = .midnight
        case "paper": self = .paper
        default: self.init(theme.presentation)
        }
    }
}

enum ThemeDebug {
    /// Pinned visual harnesses force an appearance from outside the app.
    /// The stored default theme yields to it so approved references stay valid.
    static let pinnedAppearance: Bool = {
        #if DEBUG
        let pinned = ["NAVIGATION_MODE", "CONTROLS_MODE", "GUIDE_MODE"]
        return pinned.contains { ProcessInfo.processInfo.environment[$0] != nil }
        #else
        return false
        #endif
    }()

    /// UI tests read the painted colors (ThemeChrome.swift) and the angle of
    /// the 3D figure through an accessibility value. Off unless a test launch
    /// asks for it.
    static let probing: Bool = {
        #if DEBUG
        let process = ProcessInfo.processInfo
        return UUID(uuidString: process.environment["WORKOUT_TEST_ID"] ?? "") != nil
            && process.arguments.contains("-themeProbe")
        #else
        return false
        #endif
    }()
}

@MainActor @Observable
final class AppTheme {
    private(set) var setting: ThemeSetting
    private(set) var review: ThemeSettingsReview?
    private(set) var saving = false
    private(set) var loadFailed = false
    /// The change to retry after a failed write.
    var failure: ThemeChange?
    /// A settings review, including any pending retry, belongs to one grant.
    @ObservationIgnored private weak var reviewStore: TrainingStore?
    /// Another change arrived first (for example a restore).
    var changedElsewhere = false
    /// The store refused the change (unreadable colors or no custom theme).
    var refused = false

    @ObservationIgnored private let cache: URL
    #if DEBUG
    @ObservationIgnored private var failNext = false
    @ObservationIgnored private var staleNext = false
    #endif

    private struct Cached: Codable {
        var theme: String
        var custom: CustomTheme?
    }

    init() {
        var folder = URL.applicationSupportDirectory
        #if DEBUG
        TrainingDebug.scope(&folder)
        #endif
        cache = folder.appending(path: "theme-cache.json")
        var start = ThemeSetting.default
        if let data = try? Data(contentsOf: cache), let cached = try? JSONDecoder().decode(Cached.self, from: data),
           let name = ThemeName(rawValue: cached.theme), name != .custom || cached.custom != nil {
            start = ThemeSetting(name: name, custom: cached.custom)
        }
        setting = start.readable
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        failNext = TrainingDebug.testing && arguments.contains("-failFirstTheme")
        staleNext = TrainingDebug.testing && arguments.contains("-staleFirstTheme")
        #endif
    }

    /// The theme shown, or nil to follow the phone ("system").
    var shown: (theme: WorkoutTheme, scheme: ThemeScheme)? {
        guard setting.name != .system else { return nil }
        let resolved = setting.resolved(system: .dark)
        return (WorkoutTheme(resolved), resolved.scheme)
    }

    /// "Midnight", "System" or "Custom".
    var title: String {
        switch setting.name {
        case .system: "System"
        case .custom: "Custom"
        case .builtIn(let id): BuiltInTheme.named(id)?.title ?? "Midnight"
        }
    }

    func load(_ model: TrainingModel, afterConflict: Bool = false) async {
        guard let store = model.store, let space = model.space else { return }
        if reviewStore !== store {
            review = nil
            failure = nil
            refused = false
            changedElsewhere = false
        }
        // A delayed save blocks stale reads of that same grant. A new grant
        // still needs its own review before the next theme can be saved.
        func canApply() -> Bool {
            !Task.isCancelled && model.store === store && model.space == space
                && (!saving || reviewStore !== store || afterConflict)
        }
        do {
            let review = try await store.command(in: space) { try $0.themeSettings() }
            guard canApply() else { return }
            reviewStore = store
            apply(review)
        } catch {
            guard canApply() else { return }
            self.review = nil
            loadFailed = true
        }
    }

    private func apply(_ review: ThemeSettingsReview) {
        loadFailed = false
        self.review = review
        let next = review.setting.readable
        guard setting != next else { return }
        setting = next
        let cached = Cached(theme: setting.name.rawValue, custom: setting.custom)
        try? JSONEncoder().encode(cached).write(to: cache, options: .atomic)
    }

    /// Saves at once so the app behind the sheet shows the result.
    func change(_ change: ThemeChange, model: TrainingModel, announce: String? = nil,
                done: (@MainActor () -> Void)? = nil) {
        guard let store = model.store, let space = model.space, reviewStore === store,
              let review, !saving, !model.saving else { return }
        saving = true
        failure = nil
        let stamp = TrainingWrite(at: TrainingModel.now, ids: RandomIDs())
        let draft = model.snapshot?.draft?.program.id
        #if DEBUG
        let fail = failNext
        let stale = staleNext
        failNext = false
        staleNext = false
        #endif
        Task {
            defer { saving = false }
            do {
                #if DEBUG
                if stale {
                    // Another phone's change arrives between reading and saving.
                    try await store.command(in: space) { tx in
                        _ = try tx.put(.accountSettings, payload: #"{"id":"settings","theme":"plum","createdAt":1,"updatedAt":2}"#)
                    }
                }
                #endif
                let (written, snapshot) = try await store.command(in: space) { tx in
                    let written = try tx.changeTheme(change, reviewing: review, stamp)
                    #if DEBUG
                    if fail { throw CocoaError(.fileWriteOutOfSpace) }
                    #endif
                    // Settings share the space version. Refresh the lineup's
                    // review so the next program action is not seen as stale.
                    return (written, try tx.trainingSnapshot(draft: draft))
                }
                model.committed(to: store)
                guard model.store === store, model.space == space else { return }
                apply(written)
                if !model.saving { model.snapshot = snapshot }
                if let announce { UIAccessibility.post(notification: .announcement, argument: announce) }
                done?()
            } catch {
                #if DEBUG
                await model.debug.afterReply(.theme)
                #endif
                // Never offer this change again to whoever is shown now.
                guard model.store === store else { return }
                switch error {
                case ThemeSettingsError.stale:
                    changedElsewhere = true
                    await load(model, afterConflict: true)
                case ThemeSettingsError.invalid:
                    refused = true
                default:
                    failure = change
                }
            }
        }
    }
}

/// Applies the theme to everything inside, sheets and alerts included.
struct AppThemeModifier: ViewModifier {
    let theme: AppTheme
    let model: TrainingModel

    private struct LoadKey: Equatable {
        let opened: Bool
        let history: Int
    }

    func body(content: Content) -> some View {
        themed(content)
            .environment(theme)
            // After opening, reopening and a restore.
            .task(id: LoadKey(opened: model.snapshot != nil, history: model.historyRevision)) {
                await theme.load(model)
            }
    }

    @ViewBuilder private func themed(_ content: Content) -> some View {
        if ThemeDebug.pinnedAppearance {
            content.workoutChrome(window: true)
        } else {
            let shown = theme.shown
            content
                .themeProbe("theme.probe.app")
                .workoutChrome(window: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { (shown?.theme.base ?? .clear).ignoresSafeArea() }
                .environment(\.workoutThemeOverride, shown?.theme)
                // The window's style reaches sheets, alerts and the keyboard,
                // and returns to the phone's appearance for System.
                .onChange(of: shown?.scheme, initial: true) { _, scheme in Self.style(scheme) }
        }
    }

    @MainActor private static func style(_ scheme: ThemeScheme?) {
        let style: UIUserInterfaceStyle = switch scheme {
        case .dark: .dark
        case .light: .light
        case nil: .unspecified
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }
}

extension View {
    func workoutAppTheme(_ theme: AppTheme, model: TrainingModel) -> some View {
        modifier(AppThemeModifier(theme: theme, model: model))
    }
}
