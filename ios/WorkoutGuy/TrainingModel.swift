import SwiftUI
import WorkoutDomain
import WorkoutStore
import WorkoutSync

struct RandomIDs: IDSource {
    func nextID() -> String { UUID().uuidString.lowercased() }
}

@MainActor @Observable
final class TrainingModel {
    let alerts: RestAlerts
    @ObservationIgnored private let restCue = RestCue()

    init() {
        let center: any RestNotificationCenter
        #if DEBUG
        center = debug.notificationCenter()
        #else
        center = SystemRestNotifications()
        #endif
        alerts = RestAlerts(center: center, now: { TrainingModel.now })
        alerts.onExpiry = { [weak self] _ in self?.persistExpiry() }
        alerts.onCue = { [restCue] _ in restCue.play() }
    }

    private(set) var recoveryClock = TrainingModel.now

    func refreshRecoveryClock() {
        recoveryClock = Self.now
    }

    /// Updates the reminder in place. Notices with Undo stay on screen.
    func updateBackupFacts(_ change: (inout BackupFacts) -> Void) {
        guard var latest = snapshot, var facts = latest.backup else { return }
        change(&facts)
        latest.backup = facts
        let (copied, recovered) = (copyNotice, recoveryNotice)
        snapshot = latest
        copyNotice = copied
        recoveryNotice = recovered
    }

    func activate() {
        // Clock corrections can make an empty Recently deleted list visible again.
        refreshRecoveryClock()
        alerts.refresh()
        persistExpiry()
    }

    func persistExpiry() {
        guard !saving, !showFailure, alerts.observed != nil else { return }
        // As with Retry, use the original observation even after clock rollback.
        save()
    }

    private(set) var store: TrainingStore?
    private(set) var space: ShownSpace?
    /// The one SQLite writer for this installation, shared with AccountService.
    private(set) var writer: WorkoutStore?
    /// Set while signed in: training opens only through this grant.
    @ObservationIgnored private var account: (service: AccountService, scope: ScopeToken)?
    var accountScope: ScopeToken? { account?.scope }
    var ownerJournalScope: ScopeToken?
    /// Recreate tab-local state even if SwiftUI coalesces a grant change into one render.
    private(set) var scopeRevision = 0
    /// The store holds account data and no grant is open. AccountModel shows
    /// the account gate instead of "Couldn't open workouts".
    private(set) var accountOwned = false
    /// After each committed edit while signed in (web runner: sync 2 s after an edit).
    @ObservationIgnored var onAccountEdit: (() -> Void)?
    /// Every committed edit reports here, so none waits for the periodic sync.
    func committed(to store: TrainingStore) {
        if self.store === store, !store.isLocal { onAccountEdit?() }
    }
    /// The built-in catalog, plus the shared exercises saved for this account.
    private(set) var library = ExerciseLibrary.builtIn

    /// After entering an account, sharing an exercise or a refresh from the server.
    func loadLibrary() async {
        guard let store, !store.isLocal, let space,
              let shared = try? await store.command(in: space, { try $0.sharedEntries() }),
              self.store === store else { return }
        let merged = ExerciseLibrary.builtIn.merging(shared)
        guard merged.entries != library.entries else { return }
        library = merged
        // Muscles are worked out when history loads.
        historyRevision += 1
    }

    /// False while a client's space is shown: only their trainer makes programs.
    var canEditPrograms = true
    /// False while a trainer shows a client's space: the notes there are the client's.
    var canWriteNotes = true
    var snapshot: TrainingSnapshot? {
        willSet { copyNotice = nil; recoveryNotice = nil }
    }
    // Lists can retain a removed editor through undo. A new workout,
    // logged set or timer return retires it. Notes and pauses only
    // refresh the submission target. This generation never goes to disk.
    private(set) var setEditorGeneration: Int64 = 0
    func applyCorrectionSnapshot(_ committed: TrainingSnapshot) {
        // Crossing the session boundary must not revive a retained set entry.
        if (snapshot?.session == nil) != (committed.session == nil) { setEditorGeneration += 1 }
        snapshot = committed
    }
    var saving = false
    private(set) var openFailed = false
    var timerLibrary: TimerLibrary?
    var timerScreenID = UUID()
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
    var historyRevision = 0
    /// Only successful Log actions can announce records. Never restored from disk.
    private(set) var loggedPerformance: RecordValue?

    func finishRecordNotice(for log: RecordValue) {
        if loggedPerformance == log { loggedPerformance = nil }
    }

    var correction: DurationCorrection?
    /// Undo offers and problems for workout corrections (TrainingModel+Corrections.swift).
    var corrections = CorrectionState()
    private(set) var blockingRepeatTap = false
    // Only an explicit start should cue the first phase. Restored clocks open silently.
    @ObservationIgnored var freshInterval = false

    #if DEBUG
    let debug = TrainingDebug()
    nonisolated static var testing: Bool { TrainingDebug.testing }
    var testHistoryZone = TrainingDebug.initialHistoryZone
    #endif

    nonisolated static var now: Int64 {
        #if DEBUG
        if let at = TrainingDebug.now { return at }
        #endif
        return Int64(Date.now.timeIntervalSince1970 * 1000)
    }

    func invalidateShownSpace() {
        saving = false
        editor = nil
        correction = nil
        corrections = CorrectionState()
        loggedPerformance = nil
        historyEditor = nil
        snapshot = nil
        self.space = nil
        self.store = nil
        openFailed = true
    }

    /// Opens the single writer once. Later opens reuse it, so AccountService
    /// and training never hold two connections to one file.
    func openWriter() async throws -> WorkoutStore {
        if let writer { return writer }
        var folder = URL.applicationSupportDirectory
        #if DEBUG
        TrainingDebug.scope(&folder)
        #endif
        let directory = folder
        let opened = try await Task.detached {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return try WorkoutStore(url: directory.appending(path: "workouts.sqlite"))
        }.value
        if let writer { return writer }
        writer = opened
        return opened
    }

    func open() async {
        guard snapshot == nil else { return }
        openFailed = false
        if let account {
            await enterAccount(account.service, scope: account.scope)
            return
        }
        do {
            let writer = try await openWriter()
            // A return to the local space can have a newer generation.
            // Account data opens only through AccountService (enterAccount).
            let shown = try await writer.shownSpace()
            guard shown.owner == .anonymous, shown.id == ShownSpace.local.id else {
                accountOwned = true
                alerts.leaveSpace()
                return
            }
            accountOwned = false
            let loaded = try await writer.command(in: shown) { tx in
                let snapshot = try tx.trainingSnapshot()
                return (snapshot, try snapshot.session == nil ? tx.resumedTimers() : nil)
            }
            guard self.account == nil, snapshot == nil else { return }
            snapshot = loaded.0
            timerLibrary = loaded.1
            space = shown
            store = TrainingStore(local: writer)
            #if DEBUG
            try await debug.afterOpen(snapshot, writer: writer, shown: shown)
            #endif
            alerts.update(snapshot?.session?.rest, pausedAt: snapshot?.session?.pausedAt)
        } catch StoreError.wrongSpace {
            alerts.leaveSpace()
            openFailed = true
        } catch {
            openFailed = true
        }
    }
}

// MARK: account scope (#120)

extension TrainingModel {
    /// Shows the scope's space. Nothing from a previous owner or space stays
    /// on screen: leaveScope runs first whenever the grant differs.
    func enterAccount(_ service: AccountService, scope: ScopeToken) async {
        // From the local scope, another account or another space.
        if account?.scope != scope { leaveScope() }
        account = (service, scope)
        accountOwned = true
        guard snapshot == nil else { return }
        openFailed = false
        let route = TrainingStore(account: service, scope: scope)
        do {
            let loaded = try await route.command(in: scope.shown) { tx in
                let snapshot = try tx.trainingSnapshot()
                return (snapshot, try snapshot.session == nil ? tx.resumedTimers() : nil)
            }
            // A newer grant or sign-out arrived while reading.
            guard account?.scope == scope, snapshot == nil else { return }
            snapshot = loaded.0
            timerLibrary = loaded.1
            space = scope.shown
            store = route
            alerts.update(snapshot?.session?.rest, pausedAt: snapshot?.session?.pausedAt)
            await loadLibrary()
        } catch {
            guard account?.scope == scope else { return }
            openFailed = true
        }
    }

    /// Drops everything read under the current scope, local or account.
    /// Called before any grant change is shown.
    func leaveScope() {
        scopeRevision += 1
        account = nil
        retry = nil
        showFailure = false
        timerLibrary = nil
        timerEditor = nil
        showProgramFiles = false
        draftProblem = nil
        createdInactive = nil
        openCues = []
        library = .builtIn
        invalidateShownSpace()
        openFailed = false
        historyRevision += 1
        alerts.leaveSpace()
    }

    /// After a sync brings new rows for the shown scope. Skipped while an
    /// edit or sheet is open; the next trigger reloads.
    func reloadAccount(_ scope: ScopeToken) async {
        guard let store, store.scope == scope, let space, !saving, editor == nil, historyEditor == nil,
              correction == nil, timerEditor == nil else { return }
        do {
            let offered = recoveryNotice, deletion = offered?.deletion
            let (latest, current) = try await store.command(in: space) { tx in
                var current = true
                if let deletion { current = try tx.canUndo(deletion) }
                return (try tx.trainingSnapshot(), current)
            }
            guard self.store === store, !saving, snapshot?.draft == nil else { return }
            // Setting the snapshot clears both notices. The sync that follows
            // an edit must not cut them short. Drop Undo only if its program
            // changed, and don't bring back a notice that expired meanwhile.
            let copied = copyNotice
            let kept = current && recoveryNotice?.id == offered?.id ? offered : nil
            snapshot = latest
            copyNotice = copied
            recoveryNotice = kept
            historyRevision += 1
            alerts.update(latest.session?.rest, pausedAt: latest.session?.pausedAt)
        } catch StoreError.wrongSpace {
            guard self.store === store else { return }
            invalidateShownSpace()
        } catch {}
    }
}

extension TrainingModel {
    /// Program files, restores and CSV work on the shown space, signed in or
    /// out, through the same scoped store as every other edit.
    func backupDestination() throws -> (TrainingStore, ShownSpace) {
        guard let store, let space, !saving else { throw StoreError.wrongSpace }
        return (store, space)
    }

    // A change of generation needs a fresh preview. Never carry a preview
    // across an owner or space change, even after a failed confirmation.
    func refreshBackupDestination() async throws {
        let (store, current) = try backupDestination()
        var shown = current
        // A signed-in scope never gets a newer generation. It is replaced.
        if store.isLocal, let writer {
            shown = try await writer.shownSpace()
            guard shown.owner == .anonymous, shown.id == ShownSpace.local.id else {
                throw PhoneBackupError.unsupportedDestination
            }
        }
        let latest = try await store.command(in: shown) { try $0.trainingSnapshot() }
        guard self.store === store else { throw StoreError.wrongSpace }
        space = shown
        snapshot = latest
        historyRevision += 1
        alerts.update(latest.session?.rest, pausedAt: latest.session?.pausedAt)
    }

    func history(_ dates: LocalDates) async throws -> WorkoutHistory {
        guard let store, let space else { throw StoreError.wrongSpace }
        return try await store.command(in: space) { try $0.workoutHistory(dates) }
    }

    /// The Workout tab's week: workouts on each day, Sunday first, and the calendar's mark.
    func week(at now: Int64, _ dates: LocalDates) async throws -> (workouts: [Int], mark: CalendarMark?) {
        guard let store, let space else { throw StoreError.wrongSpace }
        return try await store.command(in: space) {
            (try $0.weekWorkouts(at: now, dates), try $0.accountPreferences().storedMark)
        }
    }
}

extension TrainingModel {
    typealias Mutation = @Sendable (borrowing StoreCommand, TrainingWrite) throws -> Void

    enum Edit { case history, startInterval, plates, focus, finishDraft, programStructure }

    /// An expiry may commit by itself or alongside the next user action.
    func save(logging: Bool = false, change: ClockChange? = nil, edit: Edit? = nil, draft: DraftRoute? = nil,
              sharing: LibrarySuggestion? = nil, _ mutation: Mutation? = nil) {
        guard let store, let space, !saving, mutation != nil || draft != nil || alerts.observed != nil else { return }
        if !canEditPrograms, draft?.makesProgram == true {
            draftProblem = Self.trainerOnly
            return
        }
        saving = true
        retry = nil
        #if DEBUG
        let fault = debug.saveFault(logging: logging, change: change, correction: correction,
                                    edit: edit, draft: draft)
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
                if let sharing { try tx.queueSuggestion(sharing) }
                #if DEBUG
                try fault.check()
                #endif
                if let recovered { return recovered }
                return try tx.trainingSnapshot(draft: next)
            }
        }
        Task {
            do {
                let committed = try await pending.value
                self.committed(to: store)
                if sharing != nil { Task { await loadLibrary() } }
                // The grant or shown space changed while this was saving:
                // leaveScope already cleared the screen and the flag.
                guard self.store === store else { return }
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
                    setEditorGeneration += 1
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
                if logging, let plan = snapshot?.workout?.next?.id, let row = committed.workout?.logs[plan],
                   row["done"] == true, row["type"] != "warmup" {
                    loggedPerformance = row
                } else if let last = loggedPerformance, let plan = last["setPlanId"].key,
                          committed.workout?.logs[plan] != last {
                    loggedPerformance = nil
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
                    #if DEBUG
                    let offer = debug.recoveryOffer
                    #else
                    let offer = Duration.seconds(5)
                    #endif
                    // A retry keeps the original receipt once Undo has
                    // been tapped, even if the offer expires meanwhile.
                    Task { [weak self] in
                        try? await Task.sleep(for: offer)
                        if self?.recoveryNotice?.id == notice.id { self?.recoveryNotice = nil }
                    }
                }
                if edit == .history || edit == .programStructure {
                    historyEditor = nil
                    historyRevision += 1
                }
                // A rest can expire while the person is typing in a sheet.
                if mutation != nil || draft != nil {
                    corrections = CorrectionState()
                    editor = nil
                    correction = nil
                }
                // A delivery may have arrived after the transaction captured
                // its inputs. Drain it even when the result is a paused rest.
                saving = false
                persistExpiry()
            } catch _ where self.store !== store {
                // The space changed while this was saving. The screen is already another scope's.
            } catch StoreError.wrongSpace {
                invalidateShownSpace()
            } catch let refusal as ProgramPermissionError {
                saving = false
                editor = nil
                draftProblem = Self.refusal(refusal)
            } catch let error where error is ProgramScheduleError || error is WorkoutInputError || error is PlateSettingsError {
                editor = nil
                historyEditor = nil
                snapshot = nil
                await open()
                saving = false
                platesChanged = snapshot != nil && error is PlateSettingsError
                lineupChanged = snapshot != nil && error is ProgramScheduleError
                unsupportedMetric = snapshot != nil && error is WorkoutInputError
            } catch StoreError.invalidRecord where draft?.isRecovery == true || edit == .programStructure {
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
                draftProblem = Self.backupEditMessage(problem)
            } catch let request as DurationCorrection {
                saving = false
                correction = request
            } catch {
                saving = false
                retry = { [weak self] in self?.save(logging: logging, change: change, edit: edit, draft: draft,
                                             sharing: sharing, mutation) }
                showFailure = true
            }
        }
    }

    nonisolated static func refusal(_ error: ProgramPermissionError) -> String {
        switch error {
        case .trainerOnly: trainerOnly
        case .clientWritesNotes: "Nothing changed. Only your client writes workout notes here. You can reply to them."
        }
    }

    nonisolated static let trainerOnly = "Nothing changed. Only your trainer can change programs here."

    static func backupEditMessage(_ problem: PhoneBackupError) -> String {
        if case .rowsWouldBeSkipped(let skipped) = problem, (skipped["future"].int ?? 0) > 0 {
            return "Nothing changed. This edit would date a record more than an hour ahead. Check the phone clock or wait and try again."
        }
        return "Nothing changed. " + BackupFiles.message(problem)
    }
}
