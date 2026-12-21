import SwiftUI
import WorkoutDomain
import WorkoutStore

struct RandomIDs: IDSource {
    func nextID() -> String { UUID().uuidString.lowercased() }
}

@MainActor @Observable
final class TrainingModel {
    let alerts: RestAlerts

    init() {
        let center: any RestNotificationCenter
        #if DEBUG
        center = debug.notificationCenter()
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

    func persistExpiry() {
        guard !saving, !showFailure, alerts.observed != nil else { return }
        // As with Retry, use the original observation even after clock rollback.
        save()
    }

    private(set) var store: WorkoutStore?
    private(set) var space: ShownSpace?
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
    static var testing: Bool { TrainingDebug.testing }
    var testHistoryZone = TrainingDebug.initialHistoryZone
    #endif

    static var now: Int64 {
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

    func open() async {
        guard snapshot == nil else { return }
        openFailed = false
        do {
            var folder = URL.applicationSupportDirectory
            #if DEBUG
            TrainingDebug.scope(&folder)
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

extension TrainingModel {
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

    func history(_ dates: LocalDates) async throws -> WorkoutHistory {
        guard let store, let space else { throw StoreError.wrongSpace }
        return try await store.command(in: space) { try $0.workoutHistory(dates) }
    }
}

extension TrainingModel {
    typealias Mutation = @Sendable (borrowing StoreCommand, TrainingWrite) throws -> Void

    enum Edit { case history, startInterval, plates, focus, finishDraft, programStructure }

    /// An expiry may commit by itself or alongside the next user action.
    func save(logging: Bool = false, change: PauseChange? = nil, edit: Edit? = nil, draft: DraftRoute? = nil,
              _ mutation: Mutation? = nil) {
        guard let store, let space, !saving, mutation != nil || draft != nil || alerts.observed != nil else { return }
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
                    // A retry keeps the original receipt once Undo has
                    // been tapped, even if the offer expires meanwhile.
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(5))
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
            } catch StoreError.wrongSpace {
                invalidateShownSpace()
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
                retry = { [weak self] in self?.save(logging: logging, change: change, edit: edit, draft: draft, mutation) }
                showFailure = true
            }
        }
    }

    static func backupEditMessage(_ problem: PhoneBackupError) -> String {
        if case .rowsWouldBeSkipped(let skipped) = problem, (skipped["future"].int ?? 0) > 0 {
            return "Nothing changed. This edit would date a record more than an hour ahead. Check the phone clock or wait and try again."
        }
        return "Nothing changed. " + BackupFiles.message(problem)
    }
}
