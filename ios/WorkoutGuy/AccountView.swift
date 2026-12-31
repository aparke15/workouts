import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import WorkoutDomain
import WorkoutStore
import WorkoutSync

struct SetsCSVExport: Transferable {
    let data: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { $0.data }
    }
}

/// The Account tab: sign-in and sync (#120), storage, file tools and the
/// account's personal preferences (web AccountSettingsCard).
struct AccountView: View {
    @Environment(TrainingModel.self) private var model
    @Environment(AccountModel.self) private var account
    @Environment(\.workoutTheme) private var theme
    @Environment(\.timeZone) private var zone
    @Environment(\.dynamicTypeSize) private var size
    @Binding var showBackups: Bool
    @State private var preferences: AccountPreferences?
    @State private var loadFailed = false
    @State private var pending: PreferenceChange?
    @State private var ownEmoji = ""
    @State private var notice: Notice?
    @State private var document: SetsCSVExport?
    @State private var exporting = false
    @State private var exportTask: Task<Void, Never>?
    @ScaledMetric(relativeTo: .title3) private var swatch = 44.0

    private struct PreferenceRetry {
        let change: PreferenceChange
        let review: AccountPreferences
    }

    private struct Notice: Identifiable {
        let title, message: String
        var retry: PreferenceRetry?
        var id: String { title + message }
    }

    var body: some View {
        ScrollView {
            if account.snapshot.phase != .unavailable {
                AccountSyncCard().padding(.horizontal).padding(.bottom, 12)
            }
            WorkoutCard {
                VStack(alignment: .leading, spacing: 8) {
                    Label("On this iPhone", systemImage: "iphone").font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(model.store?.isLocal == false
                         ? "Signed in. Backups, program files and CSV export cover workouts made while signed out."
                         : account.snapshot.phase == .unavailable
                            ? "Your workouts are stored locally. Sync is off."
                            : "Your workouts are stored locally until you sign in.")
                        .foregroundStyle(theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Backups", systemImage: "externaldrive") { showBackups = true }
                        .buttonStyle(WorkoutButtonStyle(variant: .primary))
                        .accessibilityHint("Export or restore a backup using Files")
                        .accessibilityIdentifier("account.backups")
                }
            }.padding(.horizontal)
            WorkoutCard {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Settings", systemImage: "gearshape").font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Button("Program files", systemImage: "doc") { model.showProgramFiles = true }
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                        .accessibilityIdentifier("workout.files")
                        .accessibilityHint("Import a program or export one from this iPhone")
                    Button("Bar and plates", systemImage: "dumbbell") { model.editor = .plates(nil) }
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                        .accessibilityIdentifier("account.plates")
                }
            }.padding(.horizontal).padding(.vertical, 12)
            preferencesCard.padding(.horizontal)
            exportCard.padding()
            CoachingAccountCard().padding([.horizontal, .bottom])
            AccountDeletionSection().padding([.horizontal, .bottom])
        }
        .task(id: model.historyRevision) { await load() }
        .alert(item: $notice) { notice in
            if let retry = notice.retry {
                return Alert(title: Text(notice.title), message: Text(notice.message),
                             primaryButton: .default(Text("Retry")) { choose(retry.change, reviewing: retry.review) },
                             secondaryButton: .cancel())
            }
            return Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("OK")))
        }
        .fileExporter(isPresented: $exporting, item: document, contentTypes: [.commaSeparatedText],
                      defaultFilename: document?.filename) { result in
            document = nil
            switch result {
            case .success: exported()
            case .failure(let error): report(error, title: "Couldn’t save sets")
            }
        } onCancellation: { document = nil }
        .onDisappear { exportTask?.cancel() }
    }

    // MARK: preferences

    private var preferencesCard: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Preferences", systemImage: "slider.horizontal.3").font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Saved on this iPhone.").foregroundStyle(theme.dim)
                }
                ThemeSettingsLink()
                if let preferences {
                    units(preferences)
                    marks(preferences)
                    countdown(preferences)
                    workoutView(preferences)
                } else if loadFailed {
                    Text("Preferences are unavailable.").foregroundStyle(theme.dim)
                    Button("Try again") { Task { await load() } }
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                        .accessibilityIdentifier("settings.reload")
                } else {
                    ProgressView("Loading preferences").frame(maxWidth: .infinity)
                }
            }
            .disabled(pending != nil || model.saving)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.card")
    }

    private func units(_ preferences: AccountPreferences) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Units").font(.headline).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                ForEach(["lb", "kg"], id: \.self) { unit in
                    option(unit, spoken: unit == "lb" ? "Pounds" : "Kilograms",
                           selected: preferences.explicitUnit == unit,
                           id: "settings.unit.\(unit)", .unit(unit))
                }
            }
            Text(preferences.explicitUnit == nil
                 ? "New exercises start in kg and weigh-ins in lb. Choose a unit to use it for both."
                 : "For new exercises and weigh-ins. Each exercise keeps the unit it has.")
                .font(.footnote).foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func marks(_ preferences: AccountPreferences) -> some View {
        var choices = CalendarMark.colors.map(CalendarMark.color) + CalendarMark.presets.map(CalendarMark.emoji)
        if let stored = preferences.storedMark, !choices.contains(stored) { choices.append(stored) }
        let trimmed = JSNumber.webTrimmed(ownEmoji)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Workout days on the calendar").font(.headline).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: swatch), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(choices, id: \.self) { mark in
                    let selected = preferences.storedMark == mark
                    let shape = RoundedRectangle(cornerRadius: 12)
                    Button { choose(.mark(mark)) } label: {
                        CalendarMarkView(mark: mark, dot: 14)
                            .frame(width: swatch, height: swatch)
                            .background(selected ? theme.raised : Color.clear, in: shape)
                            .overlay(shape.strokeBorder(selected ? theme.ink : theme.line, lineWidth: selected ? 2 : 1))
                            .contentShape(shape)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(mark.spokenName)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier(mark.identifier)
                }
            }
            Text(preferences.storedMark == nil
                 ? "Until you choose, trained days show a plain dot."
                 : "Trained days show this mark.")
                .font(.footnote).foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                                 : AnyLayout(HStackLayout(spacing: 8))
            layout { emojiField(trimmed) }
        }
    }

    @ViewBuilder private func emojiField(_ trimmed: String) -> some View {
        TextField("Or type an emoji", text: $ownEmoji, prompt: Text("Or type an emoji").foregroundColor(theme.systemPrompt))
            .textFieldStyle(.roundedBorder).workoutSystemSurface()
            .frame(minHeight: 44)
            .submitLabel(.done)
            .onSubmit { useOwnEmoji(trimmed) }
            .accessibilityLabel("Your own emoji")
            .accessibilityIdentifier("settings.mark.custom")
        Button("Use it") { useOwnEmoji(trimmed) }
            .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .small, expand: false, readableWhenDisabled: true))
            .disabled(!CalendarMark.isEmoji(trimmed))
            .accessibilityHint("Marks trained days with the emoji you typed")
            .accessibilityIdentifier("settings.mark.use")
    }

    private func useOwnEmoji(_ trimmed: String) {
        guard CalendarMark.isEmoji(trimmed) else { return }
        ownEmoji = ""
        choose(.mark(.emoji(trimmed)))
    }

    /// Same field and choices as the Timers picker (web CountdownSetting).
    private func countdown(_ preferences: AccountPreferences) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Get-ready countdown").font(.headline).accessibilityAddTraits(.isHeader)
            optionRow {
                ForEach(IntervalTimer.countdownOptions, id: \.self) { seconds in
                    option(seconds == 0 ? "Off" : "\(seconds)s",
                           spoken: seconds == 0 ? "Countdown off" : "\(seconds) seconds",
                           selected: preferences.countdown == seconds,
                           id: "settings.countdown.\(seconds)", .countdown(seconds))
                }
            }
            Text("Before interval timers and timed sets start. Rest starts straight away.")
                .font(.footnote).foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.countdown")
    }

    /// Same field as the Workout tab picker, which appears with several active programs.
    private func workoutView(_ preferences: AccountPreferences) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("With several active programs, the Workout tab shows")
                .font(.headline).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            optionRow {
                ForEach([WorkoutListView.programs, .combined], id: \.self) { view in
                    let title = view == .programs ? "By program" : "Combined"
                    option(title, spoken: title, selected: preferences.workoutView == view,
                           id: "settings.workoutView.\(view.rawValue)", .workoutView(view))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.workoutView")
    }

    /// One row of choices, stacked at accessibility sizes so labels never truncate.
    private func optionRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8))
                                             : AnyLayout(HStackLayout(spacing: 8))
        return layout { content() }
    }

    private func option(_ title: String, spoken: String, selected: Bool, id: String,
                        _ change: PreferenceChange) -> some View {
        Button(title) { choose(change) }
            .buttonStyle(WorkoutButtonStyle(variant: selected ? .primary : .secondary, size: .small))
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier(id)
    }

    private func load() async {
        do {
            preferences = try await model.accountPreferences()
            loadFailed = false
        } catch {
            if preferences == nil { loadFailed = true }
        }
    }

    private func choose(_ change: PreferenceChange, reviewing original: AccountPreferences? = nil) {
        guard let review = original ?? preferences, pending == nil else { return }
        pending = change
        Task {
            defer { pending = nil }
            do {
                preferences = try await model.changePreference(change, reviewing: review)
                UIAccessibility.post(notification: .announcement, argument: announcement(change))
            } catch PreferenceError.stale {
                await load()
                notice = Notice(title: "Settings changed",
                                message: "Another change was saved first. Check the current settings and try again.")
            } catch {
                await load()
                // Reload for display, but compare Retry against the setting originally shown.
                let retry = BackupFiles.canRetryRestore(error) ? PreferenceRetry(change: change, review: review) : nil
                report(error, title: "Couldn’t save setting", retry: retry, preference: true)
            }
        }
    }

    private func announcement(_ change: PreferenceChange) -> String {
        switch change {
        case .unit(let unit): unit == "lb" ? "Pounds selected" : "Kilograms selected"
        case .mark(let mark): "\(mark.spokenName) selected"
        case .countdown(let seconds): seconds == 0 ? "Countdown off" : "\(seconds) second countdown selected"
        case .workoutView(let view): view == .programs ? "By program selected" : "Combined selected"
        }
    }

    // MARK: CSV

    private var exportCard: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("Spreadsheet export", systemImage: "tablecells").font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Every logged set, skips included, oldest first. Weights stay in the unit they were logged in. The file includes your notes, so save it somewhere private.")
                    .foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Export every set (CSV)", systemImage: "square.and.arrow.up", action: exportSets)
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .disabled(exportTask != nil)
                    .accessibilityHint("Saves a CSV file to Files")
                    .accessibilityIdentifier("account.exportSets")
            }
        }
    }

    private var exportCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        #if DEBUG
        if let test = model.testHistoryZone { calendar.timeZone = test }
        #endif
        return calendar
    }

    private func exportSets() {
        guard exportTask == nil else { return }
        let calendar = exportCalendar
        exportTask = Task {
            defer { exportTask = nil }
            do {
                let (store, space) = try model.backupDestination()
                let at = TrainingModel.now
                let text = try await store.command(in: space) { tx in try tx.exportSets(calendar: calendar) }
                try Task.checkCancellation()
                guard let text else {
                    notice = Notice(title: "Nothing to export", message: "Log a set first, then export again.")
                    return
                }
                let data = Data(text.utf8)
                let filename = SetsCSV.fileName(at: at)
                #if DEBUG
                if let dir = BackupTestFiles.directory {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try data.write(to: dir.appending(path: "sets.csv"), options: .atomic)
                    exported()
                    return
                }
                #endif
                document = SetsCSVExport(data: data, filename: filename)
                exporting = true
            } catch {
                report(error, title: "Couldn’t export sets")
            }
        }
    }

    private func exported() {
        notice = Notice(title: "Sets saved", message: "Keep the file somewhere private.")
    }

    private func report(_ error: Error, title: String, retry: PreferenceRetry? = nil, preference: Bool = false) {
        guard !(error is CancellationError), (error as? CocoaError)?.code != .userCancelled else { return }
        let message = switch error {
        case StoreError.wrongSpace where preference:
            "Another change is still saving. Try again in a moment."
        case PreferenceError.invalid:
            "Choose one of the listed options or a single emoji."
        case PhoneBackupError.unsupportedDestination, StoreError.wrongSpace:
            "Exports are available only for the personal space on this iPhone while signed out."
        default: BackupFiles.message(error)
        }
        notice = Notice(title: title, message: message, retry: retry)
    }
}
