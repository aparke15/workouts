import Foundation
import WorkoutDomain

// Corrections to finished training and changes to a planned exercise (#121
// item 3). Each command checks the reviewed rows, writes in one transaction
// and returns an in-memory receipt. Undo restores exactly the rows the
// command changed, and only while every one of them is still as it left them.

public enum CorrectionError: Error, Equatable, Sendable {
    /// The reviewed rows changed. Nothing was written.
    case changed
    /// A running workout blocks edits outside it.
    case workoutRunning
    /// Ended programs keep their history read-only until reopened.
    case programEnded
    /// Not possible for this exercise, set or week.
    case unavailable
}

/// A completed or skipped set outside a running workout, bound to the rows reviewed.
public struct CompletedSet: Sendable, Identifiable, Equatable {
    public let program: RecordKey
    public let programName: String
    public let dayName: String
    public let exercise: RecordValue
    public let plan: RecordValue
    public let log: RecordValue
    /// The exercise's visible plans in the same week, for the planned type.
    public let plans: [RecordValue]
    /// Why this set can only be viewed right now.
    public let blocked: CorrectionError?

    public var id: RecordKey { log.id }
    public var week: Int { plan["week"].int ?? 0 }
    public var setNumber: Int { plan["setNumber"].int ?? 0 }
    public var type: String? { SetRules.typeOf(exercise, plan: plan, plans: plans, log: log) }
}

struct CorrectionRowKey: Hashable, Sendable {
    let kind: RecordKind
    let id: RecordKey
}

struct CorrectionChange: Sendable {
    let kind: RecordKind
    let id: RecordKey
    /// Nil when the command created the row.
    let before: RecordValue?
    let after: RecordValue
}

/// In-memory only. A relaunch keeps the correction and drops the offer.
public struct CorrectionReceipt: Sendable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case setCorrected, setCleared, setAdded, setsChanged, perSide, edited, replaced, swappedToday
        case finishedEarly, workoutDiscarded, workoutDeleted
    }

    public let id = UUID()
    public let kind: Kind
    /// The exercise or workout name, for the notice.
    public let subject: String
    let space: ShownSpace
    let program: RecordKey
    let changes: [CorrectionChange]
    /// Every row of the program as the change left it, deleted rows included. A
    /// new log with another ID for an affected slot, a new winner, a regenerated
    /// plan or a peer edit anywhere in the program refuses the Undo.
    let image: [CorrectionRowKey: RecordValue]
    /// The running workout before an early finish or discard, reopened on undo.
    let reopening: Data?
    /// The workout revision an in-workout correction left.
    let sessionRevision: Int64?
    /// A swap can move focus to a replacement that Undo will retire.
    let previousFocus: String?
    /// Sync's own rows for swaps as they were before the change.
    var recovery = SwapRecovery()
}

public enum CorrectionAction: Sendable {
    case editSet(CompletedSet, SetCorrection, type: String?)
    case clearSet(CompletedSet)
    case editWorkoutSet(WorkoutTarget, plan: RecordKey, SetCorrection, type: String?)
    case clearWorkoutSet(WorkoutTarget, plan: RecordKey)
    case addWorkoutSet(WorkoutTarget, exercise: RecordValue)
    case replaceInWorkout(WorkoutTarget, exercise: RecordKey, name: String, startWeight: Double?)
    case swapToday(WorkoutTarget, exercise: RecordKey, name: String, startWeight: Double?)
    case finishEarly(WorkoutTarget)
    case finishAfterTimeCorrection(DurationCorrection, activeMs: Int64)
    case discardWorkout(WorkoutTarget)
    case deleteWorkout(FinishedWorkout)
    case changeSets(program: RecordKey, exercise: RecordValue, week: Int, delta: Int, scope: SetScope)
    case perSide(program: RecordKey, exercise: RecordValue, weight: Bool, amount: Bool)
    case editExercise(program: RecordKey, exercise: RecordValue, input: RecordValue)
    case replace(program: RecordKey, exercise: RecordValue, name: String, startWeight: Double?)
    case undo(CorrectionReceipt)
}

// Include program metadata and every live or deleted state. A program may
// be ended or resized without changing any of the workout's logged sets.
private let correctionKinds = RecordKind.allCases.filter { $0.role != nil }

extension StoreCommand {
    /// Run one correction and describe how to undo it. Nil when nothing changed or for an undo.
    @discardableResult
    public func correct(_ action: CorrectionAction, _ stamp: TrainingWrite) throws -> CorrectionReceipt? {
        // Corrections can follow an import from a faster clock. Validate
        // the resulting file against the real phone clock before commit.
        let recovery = try swapRecovery()
        var result = try applyCorrection(action, stamp.draftEdit)
        result?.recovery = recovery
        try checkDraftBackup(stamp)
        return result
    }

    private func applyCorrection(_ action: CorrectionAction, _ stamp: TrainingWrite) throws -> CorrectionReceipt? {
        switch action {
        case .undo(let receipt):
            try undoCorrection(receipt, stamp)
            return nil
        case let .editSet(reviewed, actual, type):
            let before = try programImage(reviewed.program)
            try correctSet(reviewed, to: actual, type: type, stamp)
            return try receipt(.setCorrected, subject: reviewed.exercise["name"].text ?? "",
                               program: reviewed.program, before: before)
        case .clearSet(let reviewed):
            let before = try programImage(reviewed.program)
            try correctSet(reviewed, to: nil, type: nil, stamp)
            return try receipt(.setCleared, subject: reviewed.exercise["name"].text ?? "",
                               program: reviewed.program, before: before)
        case let .editWorkoutSet(target, plan, actual, type):
            let (program, before, name) = try workoutImage(target, plan: plan)
            try correctWorkoutSet(target, plan: plan, to: actual, type: type, stamp)
            return try receipt(.setCorrected, subject: name, program: program, before: before, inWorkout: true)
        case let .clearWorkoutSet(target, plan):
            let (program, before, name) = try workoutImage(target, plan: plan)
            try correctWorkoutSet(target, plan: plan, to: nil, type: nil, stamp)
            return try receipt(.setCleared, subject: name, program: program, before: before, inWorkout: true)
        case let .addWorkoutSet(target, exercise):
            let (program, before, _) = try workoutImage(target, plan: nil)
            try addWorkoutSet(target, exercise: exercise, stamp)
            return try receipt(.setAdded, subject: exercise["name"].text ?? "", program: program, before: before,
                               inWorkout: true)
        case let .replaceInWorkout(target, exercise, name, startWeight),
             let .swapToday(target, exercise, name, startWeight):
            let (program, before, _) = try workoutImage(target, plan: nil)
            let session = try checkedSetSession(target)
            let day = try session.day(in: workoutProgram(session))
            guard let planned = day.exercises.first(where: { $0.id == exercise }) else { throw CorrectionError.changed }
            try target.checkAppend(planned, in: day)
            let kind: CorrectionReceipt.Kind
            if case .swapToday = action {
                try quickSwap(target, exercise: exercise, name: name, startWeight: startWeight, stamp)
                kind = .swappedToday
            } else {
                try checkMayEdit(program)
                try swap(target, exercise: exercise, name: name, startWeight: startWeight, stamp)
                kind = .replaced
            }
            return try receipt(kind, subject: planned["name"].text ?? "", program: program, before: before,
                               inWorkout: true, previousFocus: session.nextExerciseId)
        case .finishEarly(let target):
            return try closingWorkout(.finishedEarly) {
                try finishWorkout(stamp, target: target, skippingOpen: true)
            }
        case let .finishAfterTimeCorrection(request, activeMs):
            guard request.finishingEarly else { throw CorrectionError.unavailable }
            return try closingWorkout(.finishedEarly) {
                try finishWorkout(stamp, correcting: request, activeMs: activeMs)
            }
        case .discardWorkout(let target):
            return try closingWorkout(.workoutDiscarded) {
                try discardWorkout(target, stamp)
            }
        case .deleteWorkout(let target):
            guard let program = target.row["programId"].key else { throw CorrectionError.changed }
            let before = try programImage(program)
            let day = before[CorrectionRowKey(kind: .days, id: target.row["dayId"].key ?? "")]
            try deleteWorkout(target, stamp)
            return try receipt(.workoutDeleted, subject: day?["name"].text ?? "Workout", program: program,
                               before: before)
        case let .changeSets(program, exercise, week, delta, scope):
            let before = try programImage(program)
            try changeSetCount(program: program, exercise: exercise, week: week, delta: delta, scope: scope, stamp)
            return try receipt(.setsChanged, subject: exercise["name"].text ?? "", program: program, before: before)
        case let .perSide(program, exercise, weight, amount):
            try checkMayEdit(program)
            let before = try programImage(program)
            try setPerSide(program: program, exercise: exercise, weight: weight, amount: amount, stamp)
            return try receipt(.perSide, subject: exercise["name"].text ?? "", program: program, before: before)
        case let .editExercise(program, exercise, input):
            try checkMayEdit(program)
            let before = try programImage(program)
            try updateExercise(program: program, exercise: exercise, input: input, stamp)
            return try receipt(.edited, subject: input["name"].text ?? "", program: program, before: before)
        case let .replace(program, exercise, name, startWeight):
            try checkMayEdit(program)
            let before = try programImage(program)
            try replaceExercise(program: program, exercise: exercise, name: name, startWeight: startWeight, stamp)
            return try receipt(.replaced, subject: exercise["name"].text ?? "", program: program, before: before)
        }
    }

    // MARK: Completed sets

    /// The reviewed form of a winning log, or nil when it cannot be corrected on the phone.
    public func completedSet(for log: RecordValue) throws -> CompletedSet? {
        guard let id = log["programId"].key, let slot = log["setPlanId"].key,
              let program = try liveRows(.programs, program: id).first else { return nil }
        let full = try trainingProgram(id)
        guard full.progress.logs.contains(log), let plan = full.progress.plans.first(where: { $0.id == slot }),
              plan["exerciseId"] == log["exerciseId"], plan["week"] == log["week"],
              let exercise = full.progress.exercises.first(where: { $0["id"] == log["exerciseId"] }),
              let metric = exercise.phoneMetric, metric != .interval || IntervalTimer(exercise["timer"]) != nil
        else { return nil }
        let week = plan["week"].int ?? 0
        let plans = full.progress.plans.filter { $0["exerciseId"] == exercise["id"] && $0["week"].int == week }
        let day = full.progress.days.first { $0["id"] == exercise["dayId"] }
        var blocked: CorrectionError?
        if try activeSession() != nil {
            blocked = .workoutRunning
        } else if try !canRegenerate(id) {
            blocked = .programEnded
        }
        return CompletedSet(program: id, programName: program["name"].text ?? "", dayName: day?["name"].text ?? "",
                            exercise: exercise, plan: plan, log: log, plans: plans, blocked: blocked)
    }

    /// Correct or clear a set outside a workout. Clearing reopens the set,
    /// which can move the current week back, as on the web.
    private func correctSet(_ reviewed: CompletedSet, to actual: SetCorrection?, type: String?,
                           _ stamp: TrainingWrite) throws {
        guard try activeSession() == nil else { throw CorrectionError.workoutRunning }
        guard try canRegenerate(reviewed.program) else { throw CorrectionError.programEnded }
        guard let current = try completedSet(for: reviewed.log), current.plan == reviewed.plan,
              current.exercise == reviewed.exercise, current.type == reviewed.type
        else { throw CorrectionError.changed }
        if let actual {
            try rewriteLog(current.log, actual: actual, type: type, exercise: current.exercise, stamp)
        } else {
            try clearLogs(program: reviewed.program, plan: reviewed.plan.id, stamp)
        }
        try regenerate(reviewed.program, stamp, protectForeignSlots: true)
    }

    /// Correct or clear a logged or skipped set of the running workout. Rest,
    /// the next set and the logger stay put. The one-step set undo is retired.
    private func correctWorkoutSet(_ target: WorkoutTarget, plan: RecordKey, to actual: SetCorrection?,
                                  type: String?, _ stamp: TrainingWrite) throws {
        var session = try checkedSetSession(target)
        let day = try session.day(in: workoutProgram(session))
        try day.requirePhoneLogging()
        guard let row = day.plans.first(where: { $0.id == plan }),
              let exercise = day.exercises.first(where: { $0["id"] == row["exerciseId"] }),
              let log = day.logs[plan], log["exerciseId"] == row["exerciseId"], log["week"] == row["week"]
        else { throw WorkoutInputError.staleSet }
        let planned = SetRules.plannedType(exercise, plan: row, plans: day.plans)
        try target.checkSet(row, exercise: exercise, plannedType: planned)
        try target.checkLog(log, plan: row)
        let program = RecordKey(session.programId)
        if let actual {
            try rewriteLog(log, actual: actual, type: type, exercise: exercise, stamp)
        } else {
            try clearLogs(program: program, plan: plan, stamp)
        }
        try regenerate(program, stamp, protectForeignSlots: true)
        try retireSetUndo(&session)
    }

    /// One more set of this exercise in the running week only, as the web logger's "+ add set".
    private func addWorkoutSet(_ target: WorkoutTarget, exercise reviewed: RecordValue, _ stamp: TrainingWrite) throws {
        var session = try checkedSetSession(target)
        let full = try workoutProgram(session)
        let day = session.day(in: full)
        try day.requirePhoneLogging()
        guard let exercise = day.exercises.first(where: { $0.id == reviewed.id }),
              exercise == reviewed, exercise.phoneMetric != nil
        else { throw WorkoutInputError.staleSet }
        try target.checkMetric(exercise)
        try target.checkAppend(exercise, in: day)
        let week = session.week
        guard exercise.setCount(week: week) < Limits.sets,
              day.plans.filter({ $0["exerciseId"] == exercise["id"] }).count < Limits.sets
        else { throw CorrectionError.unavailable }
        let counts = SetCounts.changed(exercise, week: week, delta: 1, scope: .week, weeks: full.progress.weeks)
        try revise(.exercises, exercise, stamp) { $0["weekSetCounts"] = counts }
        try regenerate(full.program.id, stamp, editingWeek: week, creatingFor: [exercise.id],
                       protectForeignSlots: true)
        try retireSetUndo(&session)
    }

    // MARK: Program-specific editing

    /// Web `changeSetCount` with `removeSet`: one more or one fewer set for a
    /// week only, or for that week and every later week.
    private func changeSetCount(program id: RecordKey, exercise reviewed: RecordValue, week: Int, delta: Int,
                               scope: SetScope, _ stamp: TrainingWrite) throws {
        guard delta == 1 || delta == -1 else { throw CorrectionError.unavailable }
        let (full, exercise) = try editableExercise(id, reviewed)
        let progress = full.progress
        let first = exercise["activeFromWeek"].int ?? 1
        let last = exercise["activeUntilWeek"].int ?? progress.weeks
        let template = full.program["isTemplate"] == true
        guard week >= first, week <= last, week <= progress.weeks, template || week >= progress.currentWeek
        else { throw CorrectionError.unavailable }
        if delta < 0 {
            let logged = Set(progress.logs.compactMap { $0["setPlanId"].key })
            guard progress.plans.contains(where: {
                $0["exerciseId"] == exercise["id"] && $0["week"].int == week && !logged.contains($0.id)
            }) else { throw CorrectionError.unavailable }
        } else if exercise.setCount(week: week) >= Limits.sets {
            throw CorrectionError.unavailable
        }
        let counts = SetCounts.changed(exercise, week: week, delta: delta, scope: scope, weeks: progress.weeks)
        try revise(.exercises, exercise, stamp) { $0["weekSetCounts"] = counts }
        try regenerate(id, stamp, protectForeignSlots: true)
    }

    /// An explicit choice replaces the guess from the name.
    private func setPerSide(program id: RecordKey, exercise reviewed: RecordValue, weight: Bool, amount: Bool,
                           _ stamp: TrainingWrite) throws {
        let (_, exercise) = try editableExercise(id, reviewed)
        guard let side = PerSideChoice.stored(metric: exercise["metric"].text ?? "", weight: weight, amount: amount)
        else { throw CorrectionError.unavailable }
        if exercise["perSide"] == side { return }
        try revise(.exercises, exercise, stamp) { $0["perSide"] = side }
        try regenerate(id, stamp, protectForeignSlots: true)
    }

    /// Web `updateExercise`: new defaults for the current and later weeks. Past and logged weeks
    /// keep their goals, and goals set by hand stay as they are.
    private func updateExercise(program id: RecordKey, exercise reviewed: RecordValue, input: RecordValue,
                                _ stamp: TrainingWrite) throws {
        let (full, exercise) = try editableExercise(id, reviewed)
        let edited = ExerciseEdit.applying(input, to: exercise)
        if edited != exercise {
            let week = full.progress.currentWeek
            try revise(.exercises, edited, stamp) {
                $0["weekSetCounts"] = ExerciseEdit.weekSetCounts(of: exercise, editedTo: edited, currentWeek: week)
            }
        }
        try regenerate(id, stamp, protectForeignSlots: true)
    }

    /// Web `swap.swap` outside a workout: the new exercise takes the slot from
    /// the first week with nothing logged on it. History stays with the original.
    @discardableResult
    private func replaceExercise(program id: RecordKey, exercise reviewed: RecordValue, name: String,
                                startWeight: Double?, _ stamp: TrainingWrite) throws -> RecordKey {
        let (full, ex) = try editableExercise(id, reviewed)
        let progress = full.progress
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let weightOK = startWeight.map { $0.isFinite && $0 >= 0 && $0 <= Double(Limits.value) } ?? true
        guard !ex.has("swapOf"), !title.isEmpty, title.utf16.count <= Limits.name, weightOK,
              let metric = ex.phoneMetric, metric == .weighted || startWeight == nil
        else { throw CorrectionError.unavailable }
        let logs = progress.logs.filter { $0["exerciseId"] == ex["id"] }
        if logs.isEmpty {
            try revise(.exercises, Swaps.differentExercise(ex, name: title, startWeight: startWeight), stamp) { _ in }
            try regenerate(id, stamp, protectForeignSlots: true)
            return ex.id
        }
        let current = progress.currentWeek
        let loggedNow = logs.contains { $0["week"].int == current }
        let from = max(ex["activeFromWeek"].int ?? 1, current + (loggedNow ? 1 : 0))
        guard from <= progress.weeks,
              var fields = Swaps.differentExercise(ex, name: title, startWeight: startWeight).fields
        else { throw CorrectionError.unavailable }
        fields["activeFromWeek"] = .integer(Int64(from))
        fields["replacedById"] = nil
        let replacement = stamp.newRow(fields)
        try insert(.exercises, replacement)
        try revise(.exercises, ex, stamp) {
            $0["activeUntilWeek"] = .integer(Int64(from - 1))
            $0["replacedById"] = replacement["id"]
        }
        try regenerate(id, stamp, protectForeignSlots: true)
        return replacement.id
    }

    // MARK: Notes

    /// The note from the last time this exercise was done, for the workout note editor.
    public func earlierNote(exercise id: RecordKey, week: Int) throws -> EarlierNote? {
        guard let stored = try record(.exercises, key: id), stored.deletedAt == nil else { return nil }
        let exercise = try RecordValue(json: Data(stored.payload.utf8))
        return EarlierNote.find(exercise: exercise, week: week, exercises: try spaceRows(.exercises),
                                notes: try spaceRows(.exerciseNotes), programs: try spaceRows(.programs))
    }

    // MARK: Undo

    private func closingWorkout(_ kind: CorrectionReceipt.Kind, _ close: () throws -> Void) throws -> CorrectionReceipt? {
        guard let running = try session(), let saved = try activeSession() else { throw CorrectionError.changed }
        let program = RecordKey(running.programId)
        let before = try programImage(program)
        let day = before[CorrectionRowKey(kind: .days, id: RecordKey(running.dayId))]
        try close()
        return try receipt(kind, subject: day?["name"].text ?? "Workout", program: program,
                           before: before, reopening: saved)
    }

    private func undoCorrection(_ receipt: CorrectionReceipt, _ stamp: TrainingWrite) throws {
        guard receipt.space == space else { throw StoreError.wrongSpace }
        let running = try session()
        if let revision = receipt.sessionRevision {
            guard let running, running.revision == revision, RecordKey(running.programId) == receipt.program
            else { throw CorrectionError.changed }
        } else if receipt.reopening != nil {
            guard running == nil, try !hasStandaloneRun else { throw CorrectionError.changed }
        } else if receipt.kind != .workoutDeleted, running != nil {
            throw CorrectionError.workoutRunning
        }
        // Check the whole program, then every changed row, before reverting any of them.
        // Nothing is written on refusal, so winners, goals and pending marks stay.
        guard try programImage(receipt.program) == receipt.image else { throw CorrectionError.changed }
        var current = [RecordValue]()
        for change in receipt.changes {
            guard let stored = try record(change.kind, key: change.id),
                  let row = try? RecordValue(json: Data(stored.payload.utf8)), row == change.after
            else { throw CorrectionError.changed }
            current.append(row)
        }
        // Versions newer than every row the command wrote, even on a slow clock. Restore
        // in the original version order so duplicate logs keep the same winner.
        let newest = current.compactMap { $0["updatedAt"].number }.max().map { $0.rounded(.down) + 1 } ?? 0
        let base = max(Double(stamp.at), newest)
        let ordered = zip(receipt.changes, current).sorted { a, b in
            let x = (a.0.before ?? a.1)["updatedAt"].number ?? 0, y = (b.0.before ?? b.1)["updatedAt"].number ?? 0
            return x != y ? x < y : (a.0.kind.rawValue, a.0.id) < (b.0.kind.rawValue, b.0.id)
        }
        let time = stamp.time
        // Only competing logs for one slot need distinct versions. A large
        // week edit must not move the timestamp forward for every plan.
        var versions = [RecordKey: (original: Double, next: Double)]()
        for (change, row) in ordered {
            var next = base
            if change.kind == .setLogs, let before = change.before,
               let slot = before["setPlanId"].key, let original = before["updatedAt"].number {
                if let previous = versions[slot] {
                    next = previous.original == original ? previous.next : max(previous.next + 1, previous.next.nextUp)
                }
                versions[slot] = (original, next)
            }
            let version = RecordValue.numeric(next)
            if let before = change.before, var fields = before.fields {
                fields["updatedAt"] = version
                try write(change.kind, .object(fields))
            } else if var fields = row.fields {
                fields["deletedAt"] = time
                fields["updatedAt"] = version
                try write(change.kind, .object(fields))
                if change.kind == .setPlans { try rememberSwapDeletion(.object(fields)) }
            }
        }
        try restoreSwapRecovery(receipt, stamp)
        if let saved = receipt.reopening {
            var reopened = try JSONDecoder().decode(WorkoutSession.self, from: saved)
            reopened.rest = nil
            if let interval = reopened.interval {
                let day = try reopened.day(in: workoutProgram(reopened))
                reopened.interval = try interval.restored(in: day)
            }
            reopened.undoSequence = nil
            reopened.typeEditSequence = nil
            reopened.revision = version
            try setActiveSession(JSONEncoder().encode(reopened))
        } else if receipt.sessionRevision != nil, var workout = running {
            if receipt.kind == .swappedToday || receipt.kind == .replaced {
                workout.nextExerciseId = receipt.previousFocus
            }
            try retireSetUndo(&workout)
        }
    }

    // MARK: Helpers

    private func editableExercise(_ id: RecordKey, _ reviewed: RecordValue) throws -> (TrainingProgram, RecordValue) {
        guard try activeSession() == nil else { throw CorrectionError.workoutRunning }
        guard try canRegenerate(id) else { throw CorrectionError.programEnded }
        let full = try trainingProgram(id)
        guard let exercise = full.progress.exercises.first(where: { $0.id == reviewed.id }), exercise == reviewed
        else { throw CorrectionError.changed }
        return (full, exercise)
    }

    private func rewriteLog(_ log: RecordValue, actual: SetCorrection, type: String?, exercise: RecordValue,
                            _ stamp: TrainingWrite) throws {
        guard let metric = exercise.phoneMetric, actual.metric == metric, actual.isValid
        else { throw CorrectionError.unavailable }
        if case .interval(let result) = actual {
            guard let timer = IntervalTimer(exercise["timer"]), result.isValid(for: timer)
            else { throw CorrectionError.unavailable }
        }
        if let type, !SetRules.allowedTypes(metric.rawValue).contains(type) { throw CorrectionError.unavailable }
        guard var fields = SetCorrection.corrected(log, with: actual, type: type) else { throw StoreError.invalidRecord }
        fields["updatedAt"] = stamp.version(after: log["updatedAt"])
        try write(.setLogs, .object(fields))
    }

    /// Web `clearLog`: every live log of the slot, including a duplicate from another phone.
    private func clearLogs(program: RecordKey, plan: RecordKey, _ stamp: TrainingWrite) throws {
        let rows = try liveRows(.setLogs, program: program).filter { $0["setPlanId"].key == plan }
        guard !rows.isEmpty else { throw CorrectionError.changed }
        for row in rows {
            try revise(.setLogs, row, stamp) { $0["deletedAt"] = stamp.time }
        }
    }

    /// The saved set undo holds pre-edit plans. Never replay those after a correction.
    private func retireSetUndo(_ session: inout WorkoutSession) throws {
        try removeUndo(session.undoSequence)
        session.undoSequence = nil
        session.typeEditSequence = nil
        session.revision = version
        try setActiveSession(JSONEncoder().encode(session))
    }

    private func workoutImage(_ target: WorkoutTarget, plan: RecordKey?)
        throws -> (RecordKey, [CorrectionRowKey: RecordValue], String) {
        guard target.space == space else { throw StoreError.wrongSpace }
        guard let running = try session() else { throw WorkoutInputError.staleSet }
        // A correction can reopen an earlier slot or replace the current
        // plan. Don't let snapshot reconciliation retire a pending result.
        guard running.interval == nil else { throw CorrectionError.unavailable }
        let program = RecordKey(running.programId)
        let before = try programImage(program)
        var name = ""
        if let plan, let row = before[CorrectionRowKey(kind: .setPlans, id: plan)],
           let exercise = row["exerciseId"].key {
            name = before[CorrectionRowKey(kind: .exercises, id: exercise)]?["name"].text ?? ""
        }
        return (program, before, name)
    }

    func programImage(_ program: RecordKey) throws -> [CorrectionRowKey: RecordValue] {
        var image = [CorrectionRowKey: RecordValue]()
        for kind in correctionKinds {
            for row in try programRows(kind, program: program, includeDeleted: true) {
                image[CorrectionRowKey(kind: kind, id: row.id)] = row
            }
        }
        return image
    }

    private func receipt(_ kind: CorrectionReceipt.Kind, subject: String, program: RecordKey,
                         before: [CorrectionRowKey: RecordValue], reopening: Data? = nil,
                         inWorkout: Bool = false, previousFocus: String? = nil) throws -> CorrectionReceipt? {
        var changes = [CorrectionChange]()
        let after = try programImage(program)
        for (key, row) in after where before[key] != row {
            changes.append(CorrectionChange(kind: key.kind, id: key.id, before: before[key], after: row))
        }
        // During a first load, discarding a one-off can give up its day row
        // to the server's copy. There is nothing left to put back.
        guard before.keys.allSatisfy({ after[$0] != nil }) else { return nil }
        // Discarding an untouched workout may only clear the local session.
        guard !changes.isEmpty || reopening != nil else { return nil }
        changes.sort { ($0.kind.rawValue, $0.id) < ($1.kind.rawValue, $1.id) }
        var revision: Int64?
        if inWorkout { revision = try session()?.revision }
        return CorrectionReceipt(kind: kind, subject: subject, space: space, program: program, changes: changes,
                                 image: after,
                                 reopening: reopening, sessionRevision: revision, previousFocus: previousFocus)
    }

    private func spaceRows(_ kind: RecordKind) throws -> [RecordValue] {
        try checkReadable()
        return try db.rows("""
            SELECT payload FROM records WHERE owner = ? AND space = ? AND kind = ? AND deleted_at IS NULL
            """, space.bindings + [.text(kind.rawValue)]) { row in
            guard let payload = row.text(0) else { throw StoreError.invalidRecord }
            return try RecordValue(json: Data(payload.utf8))
        }.sorted { $0.id < $1.id }
    }
}
