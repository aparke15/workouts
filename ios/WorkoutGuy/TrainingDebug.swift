#if DEBUG
import Foundation
import WorkoutDomain
import WorkoutStore

/// Per-model UI test controls. Consume one-shot flags on the main actor before
/// scheduling a write, then check the captured fault inside its transaction.
@MainActor
final class TrainingDebug {
    private var testCenter: TestRestNotifications?
    nonisolated static var testing: Bool {
        UUID(uuidString: ProcessInfo.processInfo.environment["WORKOUT_TEST_ID"] ?? "") != nil
    }
    /// Keeps an ended Undo notice catching taps long enough for a UI test to try one.
    static var holdsEndedNotice: Bool { testing && ProcessInfo.processInfo.arguments.contains("-holdEndedNotice") }
    static var initialHistoryZone: TimeZone? {
        testing ? ProcessInfo.processInfo.environment["WORKOUT_TEST_ZONE"].flatMap(TimeZone.init(identifier:)) : nil
    }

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
    private var failProgramEdit = ProcessInfo.processInfo.arguments.contains("-failFirstProgramEdit")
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
    private var failBody = ProcessInfo.processInfo.arguments.contains("-failFirstBody")
    private var failNextHistory = ProcessInfo.processInfo.arguments.contains("-failFirstHistory")
    private var failNextLog = ProcessInfo.processInfo.arguments.contains("-failFirstLog")
    private var failCorrectionEdit = ProcessInfo.processInfo.arguments.contains("-failFirstCorrectionEdit")
    private var failPreference = ProcessInfo.processInfo.arguments.contains("-failFirstPreference")
    private var stalePreference = ProcessInfo.processInfo.arguments.contains("-stalePreference")

    /// Stale preference tests commit a competing row in the disposable UI test store.
    func preferenceFault(_ store: TrainingStore, in space: ShownSpace, at time: Int64) async throws -> WriteFault {
        guard Self.testing else { return WriteFault(inject: false) }
        if stalePreference {
            stalePreference = false
            try await store.command(in: space) { tx in
                let row: RecordValue = [
                    "id": "settings", "unit": "kg", "mark": ["kind": "color", "color": "blue"],
                    "createdAt": 1, "updatedAt": .integer(time),
                ]
                try tx.put(.accountSettings, payload: String(decoding: row.jsonData(), as: UTF8.self))
            }
        }
        defer { failPreference = false }
        return WriteFault(inject: failPreference)
    }

    /// One Undo finds the program changed, as when a sync brought a change.
    private var staleUndo = ProcessInfo.processInfo.arguments.contains("-staleUndo")
    func undoIsStale(_ action: CorrectionAction) -> Bool {
        guard Self.testing, staleUndo, action.isUndo else { return false }
        staleUndo = false
        return true
    }

    /// Preserve the original one-shot failure flags when an action gains Undo.
    func correctionFault(_ action: CorrectionAction) -> WriteFault {
        switch action {
        case .finishEarly:
            defer { failNextFinish = false }
            return WriteFault(inject: Self.testing && failNextFinish)
        case .finishAfterTimeCorrection:
            defer { failNextCorrection = false }
            return WriteFault(inject: Self.testing && failNextCorrection)
        case .swapToday:
            defer { failNextSwap = false }
            return WriteFault(inject: Self.testing && failNextSwap)
        case .discardWorkout:
            defer { failNextDiscard = false }
            return WriteFault(inject: Self.testing && failNextDiscard)
        case .deleteWorkout:
            defer { failNextHistory = false }
            return WriteFault(inject: Self.testing && failNextHistory)
        default:
            defer { failCorrectionEdit = false }
            return WriteFault(inject: Self.testing && failCorrectionEdit)
        }
    }

    /// XCTest can freeze for a minute between two steps, longer than the
    /// program Undo offer lasts. Only a UI test that asks gets the longer offer.
    let recoveryOffer: Duration = testing && ProcessInfo.processInfo.arguments.contains("-holdRecoveryNotice")
        ? .seconds(600) : .seconds(5)

    /// Deliver one synthetic edit result after another account has opened.
    /// The switch runs outside the transaction and only under the offline test provider.
    enum LateReply: String { case setting, timer, skip, theme, correction, body }
    var switchAccount: (@MainActor () async -> Void)?
    private var lateReply: LateReply? = {
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "-lateReply"), args.indices.contains(flag + 1) else { return nil }
        return LateReply(rawValue: args[flag + 1])
    }()

    func afterReply(_ edit: LateReply) async {
        guard Self.testing, lateReply == edit, let switchAccount else { return }
        lateReply = nil
        await switchAccount()
    }

    func bodyFault() -> WriteFault {
        defer { failBody = false }
        return WriteFault(inject: Self.testing && failBody)
    }

    static func checkOfflineLaunch() -> Bool {
        let checkingLaunch = ProcessInfo.processInfo.arguments.contains("-checkOfflineLaunch")
        if checkingLaunch { precondition(URLProtocol.registerClass(LaunchNetworkGuard.self)) }
        return checkingLaunch
    }

    nonisolated static var now: Int64? {
        testing ? Int64(ProcessInfo.processInfo.environment["WORKOUT_TEST_NOW"] ?? "") : nil
    }

    static func scope(_ folder: inout URL) {
        if let name = ProcessInfo.processInfo.environment["WORKOUT_TEST_ID"], let id = UUID(uuidString: name) {
            folder.append(path: "UITests/\(id.uuidString)")
        }
    }

    func notificationCenter() -> any RestNotificationCenter {
        guard Self.testing else { return SystemRestNotifications() }
        let fake = TestRestNotifications()
        testCenter = fake
        return fake
    }

    func afterOpen(_ snapshot: TrainingSnapshot?, writer: WorkoutStore, shown: ShownSpace) async throws {
        if Self.testing, ProcessInfo.processInfo.arguments.contains("-testMetricChangeAfterRead"),
           let first = snapshot?.workout?.exercises.first, first["metric"] == "weight_reps",
           var fields = first.fields {
            // Simulate a second writer after the screen read, in the
            // UUID-scoped synthetic database only. The tap is now stale.
            fields["metric"] = "interval"
            fields["timer"] = ["repeat": 1, "restBetween": 0, "blocks": .array([["kind": "emom", "rounds": 3, "every": 30]])]
            fields["updatedAt"] = .integer(TrainingModel.now)
            let payload = String(decoding: try RecordValue.object(fields).jsonData(), as: UTF8.self)
            _ = try await writer.command(in: shown) { try $0.put(.exercises, payload: payload) }
        }
        if Self.testing, ProcessInfo.processInfo.arguments.contains("-testLastSetChangeAfterRead"),
           let day = snapshot?.workout, let next = day.next, next["setNumber"] == 2,
           let last = day.plans.first(where: { $0["exerciseId"] == next["exerciseId"] && $0["setNumber"] == 3 }),
           var fields = last.fields {
            // Only the sibling disappears. Neither the draft's own plan
            // nor the active workout revision changes before submission.
            fields["updatedAt"] = .integer(TrainingModel.now)
            fields["deletedAt"] = .integer(TrainingModel.now)
            let payload = String(decoding: try RecordValue.object(fields).jsonData(), as: UTF8.self)
            _ = try await writer.command(in: shown) { try $0.put(.setPlans, payload: payload) }
        }
        if Self.testing, ProcessInfo.processInfo.arguments.contains("-testDeliveredRest"),
           let key = snapshot?.session?.rest?.alertKey {
            testCenter?.delivered = [key]
        }
    }

    var backupClockRewound: Bool { Self.testing && rewoundBackupClock }

    func beforeRestore(_ store: TrainingStore, in space: ShownSpace, resolution: GoalResolution?) async throws {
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
    }

    func beforeImport(_ store: TrainingStore, in space: ShownSpace) async throws {
        if Self.testing && staleNextImport {
            staleNextImport = false
            try await store.command(in: space) { tx in
                try tx.put(.accountSettings, payload: #"{"id":"test-change","updatedAt":1}"#)
            }
        } else if Self.testing && failNextImport {
            failNextImport = false
            throw CocoaError(.fileWriteOutOfSpace)
        }
    }

    struct WriteFault: Sendable {
        let inject: Bool

        func check() throws {
            if inject { throw CocoaError(.fileWriteOutOfSpace) }
        }
    }

    func saveFault(logging: Bool, change: ClockChange?, correction: DurationCorrection?,
                   edit: TrainingModel.Edit?, draft: TrainingModel.DraftRoute?) -> WriteFault {
        let inject = (logging && failNextLog) || (change == .pause && failNextPause)
            || (correction != nil && failNextCorrection)
            || (Self.testing && edit == .history && failNextHistory)
            || (Self.testing && edit == .plates && failPlates)
            || (Self.testing && edit == .focus && failFocus)
            || (Self.testing && edit == .finishDraft && failDraft)
            || (Self.testing && edit == .programStructure && failProgramEdit)
            || (Self.testing && draft?.isCopy == true && failCopy)
            || (Self.testing && draft?.isRecovery == true && failRecovery)
        if draft?.isRecovery == true { failRecovery = false }
        if draft?.isCopy == true { failCopy = false }
        if edit == .finishDraft { failDraft = false }
        if edit == .programStructure { failProgramEdit = false }
        if edit == .focus { failFocus = false }
        if edit == .plates { failPlates = false }
        if edit == .history { failNextHistory = false }
        if correction != nil { failNextCorrection = false }
        if logging { failNextLog = false }
        if change == .pause { failNextPause = false }
        return WriteFault(inject: inject)
    }

    struct TimerFault: Sendable {
        let concurrent: TimerAction?
        let write: WriteFault

        @MainActor
        func beforeChange(_ store: TrainingStore, in space: ShownSpace, reviewing review: TimerLibrary?,
                          _ stamp: TrainingWrite) async throws {
            if let concurrent, let review {
                _ = try await store.command(in: space) { tx in
                    try tx.changeTimer(concurrent, reviewing: review, stamp)
                }
            }
        }
    }

    func timerFault(_ action: TimerAction?, reviewing review: TimerLibrary?) -> TimerFault {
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
        return TimerFault(concurrent: concurrent, write: WriteFault(inject: inject))
    }
}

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
