import SwiftUI
import WorkoutDomain
import WorkoutStore

@main
struct WorkoutGuyApp: App {
    private var checkingLaunch = false
    @Environment(\.scenePhase) private var phase
    @State private var model = TrainingModel()
    @State private var clockRevision = 0
    @State private var showBackups = false

    private struct DeadlineTaskID: Equatable {
        let rest: WorkoutRest?
        let clockRevision: Int
    }

    init() {
        #if DEBUG
        checkingLaunch = ProcessInfo.processInfo.arguments.contains("-checkOfflineLaunch")
        if checkingLaunch { precondition(URLProtocol.registerClass(LaunchNetworkGuard.self)) }
        #endif
    }

    var body: some Scene {
        @Bindable var model = model
        WindowGroup {
            NavigationStack {
                VStack(spacing: 0) {
                    HStack {
                        Image(systemName: "dumbbell.fill").foregroundStyle(.tint).accessibilityHidden(true)
                        Text("workout guy")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("home.title")
                            .accessibilityValue(checkingLaunch ? "Network guard active" : "")
                        Spacer()
                        if model.saving { ProgressView() }
                        if let snapshot = model.snapshot, snapshot.session == nil, model.timerLibrary == nil, snapshot.draft == nil {
                            Button { model.timers() } label: {
                                Label("Timers", systemImage: "timer")
                                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            if let lineup = snapshot.lineup {
                                Button { model.editor = .programs(lineup) } label: {
                                    Label("Programs", systemImage: "list.bullet.rectangle")
                                        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityHint("Create, copy, schedule, delete or restore a program")
                            }
                            Button { showBackups = true } label: {
                                Label("Backups", systemImage: "externaldrive")
                                    .labelStyle(.iconOnly)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("home.backups")
                            NavigationLink {
                                HistoryView()
                                    #if DEBUG
                                    .transformEnvironment(\.timeZone) { [zone = model.testHistoryZone] value in
                                        if let zone { value = zone }
                                    }
                                    #endif
                            } label: {
                                Label("History", systemImage: "calendar")
                                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                            }
                        }
                    }
                    .padding()
                    if let library = model.timerLibrary {
                        TimersView(library: library).id(model.timerScreenID)
                    } else if let snapshot = model.snapshot {
                        if let program = snapshot.program, let session = snapshot.session,
                           let day = snapshot.workout, let target = snapshot.target {
                            if let interval = session.interval, let run = interval.run, let plan = day.next,
                               let ex = day.exercises.first(where: { $0["id"] == plan["exerciseId"] }),
                               let timer = IntervalTimer(ex["timer"], countdown: interval.countdown) {
                                IntervalRunner(title: day.title(ex), timer: timer, run: run) { command, observedAt in
                                    model.save { tx, _ in
                                        try tx.interval(command, target: target, plan: plan.id, at: observedAt)
                                    }
                                }
                                .id(plan.id)
                            } else {
                                WorkoutView(program: program, day: day, session: session, target: target)
                                .id(model.focusGeneration)
                            }
                        } else if let lineup = snapshot.lineup {
                            if let draft = snapshot.draft {
                                ProgramDraftView(lineup: lineup, program: draft).id(draft.program.id)
                            } else {
                                if let notice = model.recoveryNotice {
                                    ProgramRecoveryNotice(notice: notice, lineup: lineup)
                                }
                                if lineup.schedule.entries.isEmpty {
                                    NewProgramView(lineup: lineup)
                                } else {
                                    ProgramView(lineup: lineup, programs: snapshot.currentPrograms)
                                }
                            }
                        }
                    } else if model.openFailed {
                        ContentUnavailableView {
                            Label("Couldn’t open workouts", systemImage: "externaldrive.badge.exclamationmark")
                        } description: {
                            Text("Your local data is still on this phone.")
                        } actions: {
                            Button("Try again") { Task { await model.open() } }
                        }
                    } else {
                        ProgressView("Opening workouts")
                    }
                }
                // Sheets disable their own forms. Disabling their presenter
                // would also disable Retry on the sheet's failure alert.
                .disabled(model.saving && model.correction == nil && model.editor == nil)
                .sheet(isPresented: $showBackups) { BackupView() }
                // The first import can replace NewProgramView. Keep its
                // confirmation and export list attached to the stable parent.
                .sheet(isPresented: $model.showProgramFiles) { ProgramFilesView() }
                .sheet(item: $model.editor) { editor in
                    NavigationStack {
                        ProgramEditor(program: editor.programID ?? model.snapshot?.program?.program.id ?? SlotID.oneOffs, editor: editor)
                    }
                    .interactiveDismissDisabled(model.saving)
                }
                .modifier(SaveFailureAlert(inEditor: false))
                .alert("Workout changed", isPresented: $model.unsupportedMetric) {
                    Button("OK", role: .cancel) {}
                } message: { Text("The set or exercise changed. Check the updated workout before logging again.") }
                .alert("Timers changed", isPresented: $model.timersChanged) {
                    Button("OK", role: .cancel) {}
                } message: {
                    if model.timerEditor?.isCopy == true {
                        Text("The original changed. Your draft is available to save as a new copy.")
                    } else if model.timerEditor != nil {
                        Text("Nothing was saved or started. Review your draft before trying again.")
                    } else {
                        Text("Check the latest timers before trying again.")
                    }
                }
                .alert("Plates changed", isPresented: $model.platesChanged) {
                    Button("OK", role: .cancel) {}
                } message: { Text("Review the latest bar and plate choices before saving again.") }
                .alert("Couldn’t save program", isPresented: Binding(
                    get: { model.draftProblem != nil }, set: { if !$0 { model.draftProblem = nil } }
                )) {
                    Button("OK", role: .cancel) {}
                } message: { Text(model.draftProblem ?? "") }
                .alert("Programs changed", isPresented: $model.lineupChanged) {
                    Button("OK", role: .cancel) {}
                } message: { Text("Check the latest lineup before trying again.") }
                .task { await model.open() }
                // Read the bundled exercise library off the main thread before a name is typed.
                .task { await Task.detached(priority: .utility) { _ = ExerciseLibrary.builtIn }.value }
            }
            .environment(model)
            .onChange(of: phase) {
                if phase == .active { model.activate() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                clockRevision += 1
                if phase == .active { model.activate() }
            }
            // The timing row may be scrolled offscreen. Sleep to the deadline,
            // recalculating if the clock moved back before waking.
            .task(id: DeadlineTaskID(rest: phase == .active ? model.snapshot?.session?.runningRest : nil,
                                     clockRevision: clockRevision)) {
                guard phase == .active, let rest = model.snapshot?.session?.runningRest else { return }
                while !Task.isCancelled {
                    let now = TrainingModel.now
                    if now >= rest.deadline {
                        model.alerts.tick(rest, at: now)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(rest.deadline - now))
                }
            }
        }
    }
}

/// Present only from the currently visible view, including a program sheet.
struct SaveFailureAlert: ViewModifier {
    @Environment(TrainingModel.self) private var model
    let inEditor: Bool

    func body(content: Content) -> some View {
        let presented = Binding(
            get: { model.showFailure && (model.editor != nil || model.correction != nil || model.historyEditor != nil) == inEditor },
            set: { model.showFailure = $0 }
        )
        content.alert("Couldn’t save", isPresented: presented, presenting: model.retry) { retry in
            Button("Retry") { retry() }
            Button("Cancel", role: .cancel) { model.retry = nil }
        } message: { _ in
            Text("Nothing changed. Check your entries and free space, then try again.")
        }
    }
}

private struct RandomIDs: IDSource {
    func nextID() -> String { UUID().uuidString.lowercased() }
}

@MainActor @Observable
final class TrainingModel {
    let alerts: RestAlerts

    init() {
        let center: any RestNotificationCenter
        #if DEBUG
        if Self.testing {
            let fake = TestRestNotifications()
            testCenter = fake
            center = fake
        } else {
            center = SystemRestNotifications()
        }
        #else
        center = SystemRestNotifications()
        #endif
        alerts = RestAlerts(center: center, now: { TrainingModel.now })
        alerts.onExpiry = { [weak self] _ in self?.persistExpiry() }
    }

    private(set) var recoveryClock = TrainingModel.now

    func refreshRecoveryClock() {
        recoveryClock = Self.now
    }

    func activate() {
        // Clock corrections can make an empty Recently deleted list visible again.
        refreshRecoveryClock()
        alerts.refresh()
        persistExpiry()
    }

    private func persistExpiry() {
        guard !saving, !showFailure, alerts.observed != nil else { return }
        // As with Retry, use the original observation even after clock rollback.
        save()
    }

    private var store: WorkoutStore?
    private var space: ShownSpace?
    private(set) var snapshot: TrainingSnapshot? {
        willSet { copyNotice = nil; recoveryNotice = nil }
    }
    // Lists can retain a removed editor through undo. A new workout,
    // logged set or timer return retires it. Notes and pauses only
    // refresh the submission target. This generation never goes to disk.
    private(set) var intervalEditorGeneration: Int64 = 0
    private(set) var saving = false
    private(set) var openFailed = false
    private(set) var timerLibrary: TimerLibrary?
    private(set) var timerScreenID = UUID()
    var timerEditor: TimerDraft?
    var timersChanged = false
    var timerNotice: String?
    var showProgramFiles = false
    var showFailure = false
    var lineupChanged = false
    var draftProblem: String?
    var createdInactive: RecordKey?
    var copyNotice: String?
    private(set) var recoveryNotice: RecoveryNotice?
    var platesChanged = false
    private(set) var focusGeneration = 0
    var unsupportedMetric = false
    var retry: (() -> Void)?
    var editor: Editor?
    /// Library exercises whose coaching cues are open in the logger, until the app is closed.
    var openCues: Set<String> = []
    var historyEditor: FinishedWorkout?
    private(set) var historyRevision = 0

    func backupDestination() throws -> (WorkoutStore, ShownSpace) {
        guard let store, let space, !saving else { throw StoreError.wrongSpace }
        return (store, space)
    }

    // A change of generation needs a fresh preview. Never carry a preview
    // across an owner or space change, even after a failed confirmation.
    func refreshBackupDestination() async throws {
        let (store, _) = try backupDestination()
        let shown = try await store.shownSpace()
        guard shown.owner == .anonymous, shown.id == ShownSpace.local.id else {
            throw PhoneBackupError.unsupportedDestination
        }
        let latest = try await store.command(in: shown) { try $0.trainingSnapshot() }
        space = shown
        snapshot = latest
        historyRevision += 1
        alerts.update(latest.session?.rest, pausedAt: latest.session?.pausedAt)
    }

    var backupNow: Int64 {
        #if DEBUG
        if Self.testing && rewoundBackupClock { return 0 }
        #endif
        return Self.now
    }

    func restore(_ preview: PhoneRestorePreview, resolution: GoalResolution?) async throws -> Int {
        let (store, space) = try backupDestination()
        guard preview.destination == space else { throw StoreError.wrongSpace }
        saving = true
        defer { saving = false }
        #if DEBUG
        if Self.testing && resolution != nil && staleGoalRestore {
            staleGoalRestore = false
            try await store.command(in: space) { tx in
                try tx.put(.accountSettings, payload: #"{"id":"changed-during-review","updatedAt":1}"#)
            }
        } else if Self.testing && resolution != nil && failGoalRestore {
            failGoalRestore = false
            throw CocoaError(.fileWriteOutOfSpace)
        } else if Self.testing && rewindNextRestore {
            rewindNextRestore = false
            rewoundBackupClock = true
            try await store.command(in: space) { tx in
                try tx.put(.programStates, payload: #"{"id":"test","programId":"test","status":"active","updatedAt":5}"#)
            }
        } else if Self.testing && staleNextRestore {
            rewoundBackupClock = false
            staleNextRestore = false
            try await store.command(in: space) { tx in
                try tx.put(.accountSettings, payload: #"{"id":"test-change","updatedAt":1}"#)
            }
        } else if Self.testing && failNextRestore {
            failNextRestore = false
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #endif
        let result = try await store.confirmPhoneRestoreWithSnapshot(
            preview, TrainingWrite(at: backupNow, ids: RandomIDs()), resolution: resolution)
        snapshot = result.snapshot
        historyRevision += 1
        alerts.update(nil, pausedAt: nil)
        return result.merged
    }

    func importProgram(_ preview: ProgramFilePreview) async throws -> ProgramImportResult {
        let (store, space) = try backupDestination()
        guard preview.destination == space else { throw StoreError.wrongSpace }
        saving = true
        defer { saving = false }
        #if DEBUG
        if Self.testing && staleNextImport {
            staleNextImport = false
            try await store.command(in: space) { tx in
                try tx.put(.accountSettings, payload: #"{"id":"test-change","updatedAt":1}"#)
            }
        } else if Self.testing && failNextImport {
            failNextImport = false
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #endif
        let result = try await store.confirmProgramImport(preview, TrainingWrite(at: Self.now, ids: RandomIDs()))
        snapshot = result.snapshot
        historyRevision += 1
        return result
    }

    func history(_ dates: LocalDates) async throws -> WorkoutHistory {
        guard let store, let space else { throw StoreError.wrongSpace }
        return try await store.command(in: space) { try $0.workoutHistory(dates) }
    }

    var correction: DurationCorrection?
    private(set) var blockingRepeatTap = false
    #if DEBUG
    private var testCenter: TestRestNotifications?
    static var testing: Bool {
        UUID(uuidString: ProcessInfo.processInfo.environment["WORKOUT_TEST_ID"] ?? "") != nil
    }
    var testHistoryZone: TimeZone? = TrainingModel.testing
        ? ProcessInfo.processInfo.environment["WORKOUT_TEST_ZONE"].flatMap(TimeZone.init(identifier:)) : nil
    private var rewoundBackupClock = false
    private var rewindNextRestore = ProcessInfo.processInfo.arguments.contains("-rewindFirstRestore")
    private var staleGoalRestore = ProcessInfo.processInfo.arguments.contains("-staleGoalRestore")
    private var failGoalRestore = ProcessInfo.processInfo.arguments.contains("-failGoalRestore")
    private var staleNextRestore = ProcessInfo.processInfo.arguments.contains("-staleFirstRestore")
    private var staleNextImport = ProcessInfo.processInfo.arguments.contains("-staleFirstImport")
    private var staleTimerSave = ProcessInfo.processInfo.arguments.contains("-staleTimerSave")
    private var staleTimerTrial = ProcessInfo.processInfo.arguments.contains("-staleTimerTrial")
    private var failRecovery = ProcessInfo.processInfo.arguments.contains("-failFirstRecovery")
    private var failCopy = ProcessInfo.processInfo.arguments.contains("-failFirstProgramCopy")
    private var failDraft = ProcessInfo.processInfo.arguments.contains("-failFirstDraftFinish")
    private var failFocus = ProcessInfo.processInfo.arguments.contains("-failFirstFocus")
    private var failPlates = ProcessInfo.processInfo.arguments.contains("-failFirstPlates")
    private var failTimerSave = ProcessInfo.processInfo.arguments.contains("-failFirstTimerSave")
    private var failNextImport = ProcessInfo.processInfo.arguments.contains("-failFirstImport")
    private var failNextRestore = ProcessInfo.processInfo.arguments.contains("-failFirstRestore")
    private var failNextCorrection = ProcessInfo.processInfo.arguments.contains("-failFirstCorrection")
    private var failNextPause = ProcessInfo.processInfo.arguments.contains("-failFirstPause")
    private var failNextSwap = ProcessInfo.processInfo.arguments.contains("-failFirstSwap")
    private var failNextDiscard = ProcessInfo.processInfo.arguments.contains("-failFirstDiscard")
    private var failNextFinish = ProcessInfo.processInfo.arguments.contains("-failFirstFinish")
    private var failNextHistory = ProcessInfo.processInfo.arguments.contains("-failFirstHistory")
    private var failNextLog = ProcessInfo.processInfo.arguments.contains("-failFirstLog")
    #endif

    static var now: Int64 {
        #if DEBUG
        if testing, let at = Int64(ProcessInfo.processInfo.environment["WORKOUT_TEST_NOW"] ?? "") { return at }
        #endif
        return Int64(Date.now.timeIntervalSince1970 * 1000)
    }

    func open() async {
        guard snapshot == nil else { return }
        openFailed = false
        do {
            var folder = URL.applicationSupportDirectory
            #if DEBUG
            if let name = ProcessInfo.processInfo.environment["WORKOUT_TEST_ID"], let id = UUID(uuidString: name) {
                folder.append(path: "UITests/\(id.uuidString)")
            }
            #endif
            let directory = folder
            let writer = try await Task.detached {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                return try WorkoutStore(url: directory.appending(path: "workouts.sqlite"))
            }.value
            // A return to the local space can have a newer generation.
            // This offline app cannot authorize access to an account.
            let shown = try await writer.shownSpace()
            guard shown.owner == .anonymous, shown.id == ShownSpace.local.id else {
                throw StoreError.wrongSpace
            }
            let loaded = try await writer.command(in: shown) { tx in
                let snapshot = try tx.trainingSnapshot()
                return (snapshot, try snapshot.session == nil ? tx.resumedTimers() : nil)
            }
            snapshot = loaded.0
            timerLibrary = loaded.1
            space = shown
            store = writer
            #if DEBUG
            if Self.testing, ProcessInfo.processInfo.arguments.contains("-testMetricChangeAfterRead"),
               let first = snapshot?.workout?.exercises.first, first["metric"] == "weight_reps",
               var fields = first.fields {
                // Simulate a second writer after the screen read, in the
                // UUID-scoped synthetic database only. The tap is now stale.
                fields["metric"] = "interval"
                fields["timer"] = ["repeat": 1, "restBetween": 0, "blocks": .array([["kind": "emom", "rounds": 3, "every": 30]])]
                fields["updatedAt"] = .integer(Self.now)
                let payload = String(decoding: try RecordValue.object(fields).jsonData(), as: UTF8.self)
                _ = try await writer.command(in: shown) { try $0.put(.exercises, payload: payload) }
            }
            if Self.testing, ProcessInfo.processInfo.arguments.contains("-testLastSetChangeAfterRead"),
               let day = snapshot?.workout, let next = day.next, next["setNumber"] == 2,
               let last = day.plans.first(where: { $0["exerciseId"] == next["exerciseId"] && $0["setNumber"] == 3 }),
               var fields = last.fields {
                // Only the sibling disappears. Neither the draft's own plan
                // nor the active workout revision changes before submission.
                fields["updatedAt"] = .integer(Self.now)
                fields["deletedAt"] = .integer(Self.now)
                let payload = String(decoding: try RecordValue.object(fields).jsonData(), as: UTF8.self)
                _ = try await writer.command(in: shown) { try $0.put(.setPlans, payload: payload) }
            }
            if Self.testing, ProcessInfo.processInfo.arguments.contains("-testDeliveredRest"),
               let key = snapshot?.session?.rest?.alertKey {
                testCenter?.delivered = [key]
            }
            #endif
            alerts.update(snapshot?.session?.rest, pausedAt: snapshot?.session?.pausedAt)
        } catch StoreError.wrongSpace {
            alerts.leaveSpace()
            openFailed = true
        } catch {
            openFailed = true
        }
    }

    typealias Mutation = @Sendable (borrowing StoreCommand, TrainingWrite) throws -> Void

    // Only an explicit start should cue the first phase. Restored clocks open silently.
    @ObservationIgnored var freshInterval = false
    enum Edit { case swap, discard, finish, history, startInterval, plates, focus, finishDraft }
    func readProgramReview<Value: Sendable>(
        _ read: @Sendable (borrowing StoreCommand) throws -> Value
    ) async throws -> Value {
        guard let store, let space, !saving else { throw StoreError.wrongSpace }
        return try await store.command(in: space, read)
    }

    func refreshPrograms() async {
        guard !saving else { return }
        editor = nil
        snapshot = nil
        await open()
    }

    enum DraftRoute: Sendable {
        case begin(String, DraftSource, ProgramLineup)
        case resume(RecordKey, ProgramLineup)
        case next(NextProgramReview, name: String, edits: [RecordKey: StartWeightEdit])
        case copy(RecordKey, name: ProgramCopyName, asTemplate: Bool, reviewing: ProgramLineup)
        case leave
        case recovery(ProgramRecoveryAction, title: String, reviewing: ProgramLineup)

        var isRecovery: Bool {
            if case .recovery = self { return true }
            return false
        }

        var isCopy: Bool {
            if case .copy = self { return true }
            if case .next = self { return true }
            return false
        }
    }

    /// An expiry may commit by itself or alongside the next user action.
    func save(logging: Bool = false, change: PauseChange? = nil, edit: Edit? = nil, draft: DraftRoute? = nil,
              _ mutation: Mutation? = nil) {
        guard let store, let space, !saving, mutation != nil || draft != nil || alerts.observed != nil else { return }
        saving = true
        retry = nil
        #if DEBUG
        let inject = (logging && failNextLog) || (change == .pause && failNextPause)
            || (correction != nil && failNextCorrection)
            || (Self.testing && ((edit == .swap && failNextSwap) || (edit == .discard && failNextDiscard)))
            || (Self.testing && ((edit == .finish && failNextFinish) || (edit == .history && failNextHistory)))
            || (Self.testing && edit == .plates && failPlates)
            || (Self.testing && edit == .focus && failFocus)
            || (Self.testing && edit == .finishDraft && failDraft)
            || (Self.testing && draft?.isCopy == true && failCopy)
            || (Self.testing && draft?.isRecovery == true && failRecovery)
        if draft?.isRecovery == true { failRecovery = false }
        if draft?.isCopy == true { failCopy = false }
        if edit == .finishDraft { failDraft = false }
        if edit == .focus { failFocus = false }
        if edit == .plates { failPlates = false }
        if edit == .finish { failNextFinish = false }
        if edit == .history { failNextHistory = false }
        if edit == .swap { failNextSwap = false }
        if edit == .discard { failNextDiscard = false }
        if correction != nil { failNextCorrection = false }
        if logging { failNextLog = false }
        if change == .pause { failNextPause = false }
        #endif
        let stamp = TrainingWrite(at: Self.now, ids: RandomIDs())
        let lineup = snapshot?.lineup
        let editing = snapshot?.draft?.program.id
        let pending = alerts.startChange(previous: snapshot?.session, change: change, at: stamp.at) { expired in
            try await store.command(in: space) { tx in
                if let lineup, edit != .plates { try tx.checkLineup(lineup) }
                if let expired { try tx.expireRest(expired) }
                var next = editing
                if let editing, let lineup { try tx.checkDraft(editing, reviewing: lineup) }
                var recovered: TrainingSnapshot?
                switch draft {
                case .begin(let name, let source, let review):
                    next = try tx.beginDraft(name: name, from: source, reviewing: review, stamp)
                case .resume(let id, let review):
                    try tx.checkDraft(id, reviewing: review)
                    next = id
                case .copy(let id, let name, let template, let review):
                    _ = try tx.copyProgram(id, name: name.trimmed, asTemplate: template, reviewing: review, stamp)
                case .next(let review, let name, let edits):
                    next = try tx.beginNextProgram(review, name: name, edits: edits, stamp)
                case .recovery(let action, _, let review):
                    recovered = try tx.recoverProgram(action, reviewing: review, stamp)
                case .leave: next = nil
                case nil: break
                }
                try mutation?(tx, stamp)
                #if DEBUG
                if inject { throw CocoaError(.fileWriteOutOfSpace) }
                #endif
                if let recovered { return recovered }
                return try tx.trainingSnapshot(draft: next)
            }
        }
        Task {
            do {
                let committed = try await pending.value
                // The next button may appear under the same finger before
                // the second tap arrives. Keep this gate outside SetEntry's
                // plan identity and leave numeric entry and retry available.
                if logging {
                    blockingRepeatTap = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        blockingRepeatTap = false
                    }
                }
                if logging || snapshot?.session == nil || committed.session == nil ||
                    (snapshot?.session?.interval?.run != nil && committed.session?.interval?.run == nil) {
                    intervalEditorGeneration += 1
                }
                if edit == .startInterval { freshInterval = true }
                if edit == .focus { focusGeneration += 1 }
                createdInactive = nil
                if edit == .finishDraft, let editing, let entry = committed.lineup?.schedule.entry(editing) {
                    let inactive = entry.status == .inactive
                    if inactive { createdInactive = editing }
                    UIAccessibility.post(notification: .announcement,
                                         argument: "\(entry.name) created. \(inactive ? "Inactive" : "Current").")
                }
                snapshot = committed
                if case .copy(_, let name, let template, _) = draft, let title = name.stored.string {
                    let notice = template
                        ? "\(title) saved as a template. Find it in New program."
                        : "\(title) created. Find it under Inactive in Programs."
                    copyNotice = notice
                    UIAccessibility.post(notification: .announcement, argument: notice)
                }
                if case .recovery(_, let title, _) = draft {
                    historyRevision += 1
                    let notice = RecoveryNotice(title: title, deletion: committed.deletion)
                    recoveryNotice = notice
                    UIAccessibility.post(notification: .announcement, argument: notice.text)
                    // A retry keeps the original receipt once Undo has
                    // been tapped, even if the offer expires meanwhile.
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(5))
                        if self?.recoveryNotice?.id == notice.id { self?.recoveryNotice = nil }
                    }
                }
                if edit == .history {
                    historyEditor = nil
                    historyRevision += 1
                }
                // A rest can expire while the person is typing in a sheet.
                if mutation != nil || draft != nil {
                    editor = nil
                    correction = nil
                }
                // A delivery may have arrived after the transaction captured
                // its inputs. Drain it even when the result is a paused rest.
                saving = false
                persistExpiry()
            } catch StoreError.wrongSpace {
                saving = false
                editor = nil
                correction = nil
                historyEditor = nil
                snapshot = nil
                self.space = nil
                self.store = nil
                openFailed = true
            } catch let error where error is ProgramScheduleError || error is WorkoutInputError || error is PlateSettingsError {
                editor = nil
                historyEditor = nil
                snapshot = nil
                await open()
                saving = false
                platesChanged = snapshot != nil && error is PlateSettingsError
                lineupChanged = snapshot != nil && error is ProgramScheduleError
                unsupportedMetric = snapshot != nil && error is WorkoutInputError
            } catch StoreError.invalidRecord where draft?.isRecovery == true {
                saving = false
                editor = nil
                draftProblem = "Nothing changed. This program contains an incompatible record."
            } catch StoreError.invalidRecord where draft?.isCopy == true {
                saving = false
                editor = nil
                draftProblem = "Nothing changed. The program contains an incompatible record or a conflicting ID. Review the source before copying again."
            } catch let problem as PhoneBackupError {
                saving = false
                editor = nil
                if case .rowsWouldBeSkipped(let skipped) = problem, (skipped["future"].int ?? 0) > 0 {
                    draftProblem = "Nothing changed. This edit would date a record more than an hour ahead. Check the phone clock or wait and try again."
                } else {
                    draftProblem = "Nothing changed. " + BackupFiles.message(problem)
                }
            } catch let request as DurationCorrection {
                saving = false
                correction = request
            } catch {
                saving = false
                retry = { [weak self] in self?.save(logging: logging, change: change, edit: edit, draft: draft, mutation) }
                showFailure = true
            }
        }
    }
}

#if DEBUG
/// Stop a guarded launch before Foundation can send an HTTP request.
private final class LaunchNetworkGuard: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.scheme == "https" || request.url?.scheme == "http"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { fatalError("Unexpected HTTP request during offline launch") }
    override func stopLoading() {}
}
#endif

extension TrainingModel {
    func timers(_ action: TimerAction? = nil, reviewing review: TimerLibrary? = nil,
                at time: Int64? = nil, close: Bool = false) {
        guard !saving, let store, let space, snapshot?.session == nil else { return }
        saving = true
        retry = nil
        let stamp = TrainingWrite(at: time ?? Self.now, ids: RandomIDs())
        #if DEBUG
        // A separate committed edit after the screen read, confined to
        // the synthetic UI test database.
        let concurrent: TimerAction?
        if case .save = action, Self.testing, staleTimerSave {
            staleTimerSave = false
            concurrent = .countdown(10)
        } else if case .start(let draft, true) = action, Self.testing, staleTimerTrial,
                  let id = draft.id, var saved = review?.saved.first(where: { $0.id == id }) {
            staleTimerTrial = false
            saved.name = "Changed elsewhere"
            concurrent = .save(saved)
        } else { concurrent = nil }
        let inject: Bool
        if case .save = action, Self.testing, failTimerSave, concurrent == nil {
            inject = true
            failTimerSave = false
        } else { inject = false }
        #endif
        Task {
            defer { saving = false }
            do {
                #if DEBUG
                if let concurrent, let review {
                    _ = try await store.command(in: space) { tx in
                        try tx.changeTimer(concurrent, reviewing: review, stamp)
                    }
                }
                #endif
                let result = try await store.command(in: space) { tx -> (
                    library: TimerLibrary?, snapshot: TrainingSnapshot?, recovered: Bool
                ) in
                    guard try tx.activeSession() == nil else { throw TimerError.stale }
                    if close {
                        guard try tx.resumedTimers() == nil else { throw TimerError.stale }
                        return (nil, try tx.trainingSnapshot(), false)
                    }
                    guard let action, let review else { return (try tx.timerLibrary(), nil, false) }
                    if let recovered = try tx.recoverTimerEditor(action, reviewing: review) {
                        return (recovered, nil, true)
                    }
                    let library = try tx.changeTimer(action, reviewing: review, stamp)
                    #if DEBUG
                    if inject { throw CocoaError(.fileWriteOutOfSpace) }
                    #endif
                    return (library, nil, false)
                }
                if let fresh = result.snapshot { snapshot = fresh }
                if result.library?.editor != nil { timerScreenID = UUID() }
                timerLibrary = result.library
                timerEditor = result.library?.editor
                timerNotice = nil
                if result.recovered {
                    timersChanged = true
                } else if case .start = action {
                    freshInterval = true
                } else if case .save = action {
                    timerNotice = "Timer saved"
                } else if case .undoDelete = action {
                    timerNotice = "Timer restored"
                }
            } catch StoreError.sqlite, is CocoaError {
                retry = { [weak self] in
                    self?.timers(action, reviewing: review, at: stamp.at, close: close)
                }
                showFailure = true
            } catch {
                // Space, authority and lifecycle failures must also drop
                // the draft and any retry closure before reopening.
                await reloadTimers()
            }
        }
    }

    private func reloadTimers() async {
        timerEditor = nil
        timerLibrary = nil
        timerNotice = nil
        timerScreenID = UUID()
        snapshot = nil
        await open()
        timersChanged = snapshot != nil
    }
}
