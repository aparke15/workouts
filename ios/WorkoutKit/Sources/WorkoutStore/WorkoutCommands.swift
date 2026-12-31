import Foundation
import WorkoutDomain

public enum WorkoutInputError: Error {
    case unsupportedMetric
    case staleSet
}

private enum SetActual {
    case weighted(Double, Int)
    case repsOnly(Double)
    case time(Double)
    case interval(IntervalActual)

    var metric: PhoneMetric {
        switch self {
        case .weighted: .weighted
        case .repsOnly: .repsOnly
        case .time: .time
        case .interval: .interval
        }
    }
}

extension TrainingDay {
    func requirePhoneLogging() throws {
        guard supportsPhoneLogging else { throw WorkoutInputError.unsupportedMetric }
    }
}

public struct WorkoutSession: Codable, Sendable, Equatable {
    public let programId, dayId: String
    public let week: Int
    public let startedAt: Int64
    public var pausedAt: Int64?
    public var pausedMs: Int64 = 0
    public var rest: WorkoutRest?
    public internal(set) var interval: WorkoutInterval?

    public var runningRest: WorkoutRest? {
        guard pausedAt == nil, let rest, !rest.isExpired else { return nil }
        return rest
    }

    public var stopwatch: WorkoutStopwatch {
        WorkoutStopwatch(startedAt: startedAt, pausedAt: pausedAt, pausedMs: pausedMs)
    }

    // A local reference, never exported. An old undo tap cannot undo another set.
    public var undoSequence: Int64?
    var typeEditSequence: Int64?
    public var undoingType: Bool { undoSequence != nil && undoSequence == typeEditSequence }
    // Nil for workouts saved before W3. Timer expiry alone does not invalidate an editor.
    public internal(set) var revision: Int64?
    // Local navigation only. Optional for sessions saved before this field.
    var nextExerciseId: String?
    // Local checklist only. A missing field decodes older active workouts.
    var warmupTicks: [String: Set<Int>]?
    // Appended drops are local defaults, never stored on a plan or exercise.
    var addedDrops: [DropSlot]?

    struct DropSlot: Codable, Equatable, Sendable {
        let plan, exercise: [UInt16]
        let created: Double?
        init(_ row: RecordValue) {
            plan = row.id.units
            exercise = row["exerciseId"].key?.units ?? []
            created = row["createdAt"].number
        }
    }

    public func openingType(_ exercise: RecordValue, plan: RecordValue, in day: TrainingDay) -> String? {
        if exercise.phoneMetric == .weighted, addedDrops?.contains(DropSlot(plan)) == true { return "drop" }
        return SetRules.plannedType(exercise, plan: plan, plans: day.plans)
    }

    func day(in program: TrainingProgram) -> TrainingDay {
        program.day(RecordKey(dayId), week: week, nextExercise: nextExerciseId.map { RecordKey($0) })
    }
}

/// A proposed finish, never a persisted change. Keep the end at the original
/// tap even if the user spends time correcting the active duration.
public struct DurationCorrection: Error, Sendable, Identifiable {
    fileprivate let space: ShownSpace
    fileprivate let session: WorkoutSession
    public let times: WorkoutTimes
    public let finishingEarly: Bool
    public var rewoundDuringPause: Bool {
        guard let pause = session.pausedAt else { return false }
        return times.endedAt < Double(pause)
    }
    public var needsNewStart: Bool { rewoundDuringPause || times.endedAt < times.startedAt }
    public var id: Int64 { session.startedAt }
}

/// Binds an edit or confirmation to the workout and space the person saw.
public struct WorkoutTarget: Sendable, Equatable {
    let space: ShownSpace
    let revision: Int64?
    private let exercises: [RecordKey: RecordValue]?
    private let reviewed: TrainingDay?

    init(space: ShownSpace, revision: Int64?, exercises: [RecordValue]? = nil, day: TrainingDay? = nil) {
        reviewed = day
        self.space = space
        self.revision = revision
        self.exercises = exercises.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0) }) }
    }

    func checkDrop(_ plan: RecordValue, in day: TrainingDay) throws {
        if let reviewed, reviewed.previousWeight(for: plan) != day.previousWeight(for: plan) {
            throw WorkoutInputError.staleSet
        }
    }

    func checkLog(_ log: RecordValue, plan: RecordValue) throws {
        guard reviewed?.logs[plan.id] == log else { throw WorkoutInputError.staleSet }
    }

    func checkAppend(_ exercise: RecordValue, in day: TrainingDay) throws {
        guard let reviewed, reviewed.exercises.contains(exercise),
              reviewed.plans == day.plans, reviewed.logs == day.logs else { throw WorkoutInputError.staleSet }
    }

    // A pull need not change the local stopwatch or workout revision.
    // Bind even weightless actions (skip, swap) to the reviewed metric.
    func checkMetric(_ exercise: RecordValue) throws {
        if let exercises, exercises[exercise.id]?["metric"] != exercise["metric"] {
            throw WorkoutInputError.unsupportedMetric
        }
    }

    // A timer or retry can outlive a pull changing the goal, side or slot.
    func checkSet(_ plan: RecordValue, exercise: RecordValue, plannedType: String?) throws {
        try checkMetric(exercise)
        guard let reviewed else { return }
        guard reviewed.plans.contains(plan), exercises?[exercise.id] == exercise else {
            throw WorkoutInputError.staleSet
        }
        // A sibling can change which set is last without editing this row.
        // Allow other sibling changes when they leave the reviewed type intact.
        if SetRules.plannedType(exercise, plan: plan, plans: reviewed.plans) != plannedType {
            throw WorkoutInputError.staleSet
        }
    }
}

public struct TrainingSnapshot: Sendable {
    public internal(set) var workoutSkip: WorkoutSkipReceipt?
    /// Only the committed deletion returns an undo receipt. Never persisted.
    public internal(set) var deletion: ProgramDeletion?
    /// For the reminder on the Workout tab. Nil during a workout.
    public var backup: BackupFacts?
    public let equipment: PlateSettings
    public let countdown: Int
    public let target: WorkoutTarget?
    public let pastOneOffs: [RecordValue]
    public let workoutNotes: [RecordKey: String]
    public let draft: TrainingProgram?
    public let lineup: ProgramLineup?
    public let currentPrograms: [TrainingProgram]
    /// The running program, or the most recently activated current program.
    public let program: TrainingProgram?
    public let session: WorkoutSession?
    public var workout: TrainingDay? {
        guard let session, let program else { return nil }
        return session.day(in: program)
    }
}

extension StoreCommand {
    func session() throws -> WorkoutSession? {
        try activeSession().map {
            var session = try JSONDecoder().decode(WorkoutSession.self, from: $0)
            // Legacy workouts already used the log's commit version for undo.
            if session.revision == nil { session.revision = session.undoSequence }
            return session
        }
    }

    public func trainingSnapshot(draft: RecordKey? = nil) throws -> TrainingSnapshot {
        var session = try session()
        let lineup = try session == nil ? programLineup() : nil
        let entries = lineup?.schedule.current ?? []
        let programs = try entries.map { try trainingProgram($0.id) }
        let selected = entries.max { $0.stateAt < $1.stateAt }?.id
        let id = session.map { RecordKey($0.programId) }
        var notes = [RecordKey: String]()
        if let id, let session {
            for note in try liveRows(.exerciseNotes, program: id) where note["week"].int == session.week {
                if let exercise = note["exerciseId"].key { notes[exercise] = note["text"].text }
            }
        }
        let program = try id.map { try trainingProgram($0) } ?? programs.first { $0.program.id == selected }
        // Sessions saved by older versions may still offer a superseded edit.
        if var current = session, current.undoingType {
            _ = try currentUndo(&current, program: program)
            session = current
        }
        if var current = session, let saved = current.interval, let program,
           !saved.matches(current.day(in: program)) {
            // A pull can change the next set without changing the local
            // revision. Retire the old clock and any pending fill together.
            current.interval = nil
            current.revision = version
            try setActiveSession(JSONEncoder().encode(current))
            session = current
        }
        let target = session.map { session in
            // Give-back also checks a giver with no remaining visible plans.
            let day = RecordKey(session.dayId)
            let exercises = program?.progress.exercises.filter { $0["dayId"].key == day } ?? []
            return WorkoutTarget(space: space, revision: session.revision, exercises: exercises,
                                 day: program.map { session.day(in: $0) })
        }
        return try TrainingSnapshot(
            backup: session == nil ? backupFacts() : nil, equipment: plateSettings(), countdown: session == nil ? 0 : countdownSeconds(),
            target: target,
            pastOneOffs: session == nil ? pastOneOffs() : [], workoutNotes: notes,
            draft: try draft.map { id in
                guard let lineup else { throw ProgramScheduleError.activeWorkout }
                try checkDraft(id, reviewing: lineup)
                return try trainingProgram(id)
            }, lineup: lineup, currentPrograms: programs,
            program: program, session: session)
    }

    public func startWorkout(program id: RecordKey, day: RecordKey, week: Int, _ stamp: TrainingWrite) throws {
        try beginWorkout(program: id, day: day, week: week, reopening: false, stamp)
    }

    func beginWorkout(program id: RecordKey, day: RecordKey, week: Int, reopening: Bool,
                      _ stamp: TrainingWrite) throws {
        guard try !hasStandaloneRun else { throw ProgramScheduleError.stale }
        let full = try editable(id)
        let training = full.day(day, week: week)
        // Removing newer peer skips may reveal a completed result for every plan.
        // Only the reviewed reopen path may start such a day.
        let revealedCompletion = reopening && !training.plans.isEmpty
            && training.plans.allSatisfy { training.logs[$0.id]?["done"] == true }
        guard try programSchedule().current.contains(where: { $0.id == id }),
              training.next != nil || revealedCompletion else {
            throw StoreError.invalidRecord
        }
        try training.requirePhoneLogging()
        let session = try WorkoutSession(programId: id.requireString(), dayId: day.requireString(),
                                         week: week, startedAt: stamp.at, revision: version)
        try setActiveSession(JSONEncoder().encode(session))
    }

    public func pauseWorkout(_ stamp: TrainingWrite) throws {
        guard var session = try session(), session.pausedAt == nil, session.interval?.run == nil else { return }
        var clock = session.stopwatch
        if let rest = session.runningRest, rest.deadline <= stamp.at {
            session.rest = rest.completed()
        }
        clock.pause(at: stamp.at)
        session.revision = version
        session.pausedAt = clock.pausedAt
        try setActiveSession(JSONEncoder().encode(session))
    }

    public func resumeWorkout(_ stamp: TrainingWrite) throws {
        guard var session = try session(), let pause = session.pausedAt else { return }
        var clock = session.stopwatch
        clock.resume(at: stamp.at)
        session.revision = version
        session.pausedAt = clock.pausedAt
        session.pausedMs = clock.pausedMs
        session.rest = session.rest?.resumed(from: pause, at: stamp.at)
        try setActiveSession(JSONEncoder().encode(session))
    }

    /// The observation (deadline reached or matching delivery) may predate
    /// this transaction or its retry. Never re-evaluate it against a rewound
    /// clock, or apply it to a resumed, replaced or dismissed rest.
    public func expireRest(_ observed: WorkoutRest) throws {
        // Only the coordinator observes expiry. A matching delivery or an
        // observation made before pause is still valid while frozen.
        guard var session = try session(), !observed.isExpired, session.rest == observed else { return }
        session.rest = observed.completed()
        try setActiveSession(JSONEncoder().encode(session))
    }

    public func cancelRest(sequence: Int64) throws {
        guard var session = try session(), session.rest?.sequence == sequence else { return }
        session.rest = nil
        try setActiveSession(JSONEncoder().encode(session))
    }

    /// Only a running rest changes. A paused or finished one, or the rest of
    /// another set, stays as it is.
    public func adjustRest(sequence: Int64, bySeconds seconds: Int64, _ stamp: TrainingWrite) throws {
        guard var session = try session(), session.pausedAt == nil, let rest = session.runningRest,
              rest.sequence == sequence, rest.remainingMs(at: stamp.at) > 0 else { return }
        session.rest = rest.adjusted(bySeconds: seconds, at: stamp.at)
        try setActiveSession(JSONEncoder().encode(session))
    }

    func removeUndo(_ sequence: Int64?) throws {
        if let sequence {
            try db.execute("DELETE FROM undo WHERE owner = ? AND space = ? AND sequence = ?",
                           space.bindings + [.integer(sequence)])
        }
    }

    public func logSet(target: WorkoutTarget? = nil, plan: RecordKey, weight: Double, reps: Int, type: SetChoice = .planned, _ stamp: TrainingWrite) throws {
        try recordSet(target: target, plan: plan, actual: .weighted(weight, reps), type: type, stamp)
    }

    /// Omitting the weight explicitly requests a reps-only log.
    public func logSet(target: WorkoutTarget? = nil, plan: RecordKey, reps: Double, type: SetChoice = .planned, _ stamp: TrainingWrite) throws {
        try recordSet(target: target, plan: plan, actual: .repsOnly(reps), type: type, stamp)
    }

    public func logSet(target: WorkoutTarget? = nil, plan: RecordKey, seconds: Double, type: SetChoice = .planned, _ stamp: TrainingWrite) throws {
        try recordSet(target: target, plan: plan, actual: .time(seconds), type: type, stamp)
    }

    public func logSet(target: WorkoutTarget, plan: RecordKey, interval: IntervalActual, _ stamp: TrainingWrite) throws {
        try recordSet(target: target, plan: plan, actual: .interval(interval), stamp)
    }

    public func logSelectedSet(_ target: WorkoutTarget, plan: RecordKey, interval: IntervalActual,
                               _ stamp: TrainingWrite) throws {
        try recordSet(target: target, plan: plan, actual: .interval(interval), selected: true, stamp)
    }

    public func skipSet(target: WorkoutTarget? = nil, plan: RecordKey, _ stamp: TrainingWrite) throws {
        try recordSet(target: target, plan: plan, actual: nil, stamp)
    }

    func checkedSetSession(_ target: WorkoutTarget) throws -> WorkoutSession {
        do { return try checkedSession(target) }
        catch StoreError.invalidRecord { throw WorkoutInputError.staleSet }
    }

    private func recordSet(target: WorkoutTarget?, plan: RecordKey, actual: SetActual?,
                           type: SetChoice = .planned, selected: Bool = false, _ stamp: TrainingWrite) throws {
        var session: WorkoutSession
        if let target {
            session = try checkedSetSession(target)
        } else {
            guard let current = try self.session(), current.pausedAt == nil else { throw StoreError.invalidRecord }
            session = current
        }
        let day = try session.day(in: workoutProgram(session))
        guard session.interval?.run == nil else { throw WorkoutInputError.staleSet }
        // Bind the tap to the open set the user saw. A stale submission must
        // never log the next set or replace one already committed.
        let candidate = selected ? day.plans.first(where: { $0.id == plan }) : day.next
        guard let row = candidate, row.id == plan, day.logs[plan] == nil else {
            if target != nil { throw WorkoutInputError.staleSet }
            throw StoreError.invalidRecord
        }
        try day.requirePhoneLogging()
        try recordSet(row, day: day, session: &session, target: target, actual: actual, choice: type, stamp)
    }

    func insertSkip(_ plan: RecordValue, _ stamp: TrainingWrite) throws -> RecordValue {
        try insertLog(plan, actual: nil, stamp)
    }

    private func insertLog(_ row: RecordValue, actual: SetActual?, type: String? = nil,
                           _ stamp: TrainingWrite) throws -> RecordValue {
        var fields: RecordValue.Fields = [
            "programId": row["programId"], "exerciseId": row["exerciseId"], "setPlanId": row["id"],
            "week": row["week"], "date": stamp.time, "done": .bool(actual != nil),
        ]
        switch actual {
        case .weighted(let weight, let reps):
            fields["actualWeight"] = .numeric(weight)
            fields["actualReps"] = .integer(Int64(reps))
        case .repsOnly(let reps):
            fields["actualReps"] = .numeric(reps)
        case .time(let seconds):
            fields["actualTime"] = .numeric(seconds)
        case .interval(let result):
            for (key, value) in result.fields { fields[key] = value }
        case nil: break
        }
        if actual != nil, let type { fields["type"] = .string(type) }
        let log = stamp.newRow(fields)
        try insert(.setLogs, log)
        try rememberReturnedLog(log)
        return log
    }

    // Explicit selection in a workout can address an open set out of order.
    // The normal Log set button still requires the exact next set.
    public func logSelectedSet(_ target: WorkoutTarget, plan: RecordKey, seconds: Double, type: SetChoice = .planned,
                               _ stamp: TrainingWrite) throws {
        try recordSet(target: target, plan: plan, actual: .time(seconds), type: type, selected: true, stamp)
    }

    public func logSelectedSet(_ target: WorkoutTarget, plan: RecordKey, weight: Double, reps: Int, type: SetChoice = .planned,
                               _ stamp: TrainingWrite) throws {
        try recordSet(target: target, plan: plan, actual: .weighted(weight, reps), type: type, selected: true, stamp)
    }

    public func logSelectedSet(_ target: WorkoutTarget, plan: RecordKey, reps: Double, type: SetChoice = .planned,
                               _ stamp: TrainingWrite) throws {
        try recordSet(target: target, plan: plan, actual: .repsOnly(reps), type: type, selected: true, stamp)
    }

    func logOutsideWorkout(program: RecordKey, plan: RecordKey, weight: Double, reps: Int,
                           _ stamp: TrainingWrite) throws {
        let progress = try editable(program).progress
        guard let row = progress.plans.first(where: { $0.id == plan }),
              !progress.logs.contains(where: { $0["setPlanId"].key == plan }) else { throw StoreError.invalidRecord }
        try progress.requireMetric(.weighted, for: row)
        _ = try insertLog(row, actual: .weighted(weight, reps), stamp)
        try regenerate(program, stamp)
    }

    private func recordSet(_ row: RecordValue, day: TrainingDay, session: inout WorkoutSession,
                           target: WorkoutTarget?, actual: SetActual?, choice: SetChoice, _ stamp: TrainingWrite) throws {
        guard let exercise = day.exercises.first(where: { $0["id"] == row["exerciseId"] }),
              let metric = exercise.phoneMetric, actual == nil || actual?.metric == metric
        else { throw WorkoutInputError.unsupportedMetric }
        let planned = SetRules.plannedType(exercise, plan: row, plans: day.plans)
        let opening = session.openingType(exercise, plan: row, in: day)
        let type = choice.resolved(opening)
        if let type, !SetRules.allowedTypes(metric.rawValue).contains(type) {
            throw WorkoutInputError.unsupportedMetric
        }
        if opening == "drop" { try target?.checkDrop(row, in: day) }
        try target?.checkSet(row, exercise: exercise, plannedType: planned)
        if case .interval(let result) = actual {
            guard let timer = IntervalTimer(exercise["timer"]), result.isValid(for: timer) else {
                throw WorkoutInputError.unsupportedMetric
            }
        }
        let log = try insertLog(row, actual: actual, type: type, stamp)
        session.interval = nil
        let before = try regenerate(RecordKey(session.programId), stamp)
        try saveSetUndo(session, exercise: exercise, plan: row, log: log, before: before)
        let decision = day.afterSet(row, done: actual != nil)
        session.nextExerciseId = decision["next"].text
        if session.nextExerciseId == nil {
            // Keep legacy round-order sessions free of a redundant destination.
            // Only override the fallback when it would leave an open exercise.
            let open = day.plans.lazy.filter { $0.id != row.id && day.logs[$0.id] == nil }
            let current = row["exerciseId"]
            if let first = open.first, first["exerciseId"] != current,
               open.contains(where: { $0["exerciseId"] == current }) {
                session.nextExerciseId = current.text
            }
        }
        session.rest = WorkoutRest.after(decision["rest"],
                                         replacing: session.rest, at: stamp.at, sequence: version)
        session.revision = version
        session.undoSequence = version
        try setActiveSession(JSONEncoder().encode(session))
    }

    /// Correct a completed set without adding a log, moving the logger,
    /// changing its actuals or restarting rest. A skip has no stored type.
    public func changeSetType(_ target: WorkoutTarget, plan: RecordKey, to choice: SetChoice,
                              _ stamp: TrainingWrite) throws {
        var session = try checkedSetSession(target)
        let day = try session.day(in: workoutProgram(session))
        guard session.interval?.run == nil, let row = day.plans.first(where: { $0.id == plan }),
              let exercise = day.exercises.first(where: { $0["id"] == row["exerciseId"] }),
              let metric = exercise.phoneMetric, metric != .interval,
              choice == .normal || SetRules.allowedTypes(metric.rawValue).contains(choice.rawValue),
              let log = day.logs[plan], log["done"] == true, log["exerciseId"] == exercise["id"],
              log["week"] == row["week"], log["programId"] == row["programId"], var fields = log.fields
        else { throw WorkoutInputError.staleSet }
        try target.checkSet(row, exercise: exercise,
                            plannedType: SetRules.plannedType(exercise, plan: row, plans: day.plans))
        try target.checkLog(log, plan: row)
        let type = choice.resolved(nil)
        guard log["type"].text != type else { return }
        fields["type"] = type.map(RecordValue.string)
        fields["updatedAt"] = stamp.draftEdit.version(after: log["updatedAt"])
        let edited = RecordValue.object(fields)
        try write(.setLogs, edited)
        let before = try regenerate(RecordKey(session.programId), stamp)
        try saveSetUndo(session, exercise: exercise, plan: row, log: edited, before: before, priorType: log["type"])
        session.undoSequence = version
        session.typeEditSequence = version
        session.revision = version
        try setActiveSession(JSONEncoder().encode(session))
    }

    private func saveSetUndo(_ session: WorkoutSession, exercise: RecordValue, plan: RecordValue, log: RecordValue,
                             before: [RecordValue], priorType: RecordValue? = nil) throws {
        // Undo may restore only the exact post-log plans. Include the set
        // just logged even when regeneration left its goal unchanged.
        let ids = Set(before.map(\.id)).union([plan.id])
        let after = try ids.sorted().map { id -> RecordValue in
            guard let stored = try record(.setPlans, key: id) else { throw StoreError.invalidRecord }
            return try RecordValue(json: Data(stored.payload.utf8))
        }
        var undo: RecordValue.Fields = ["log": log, "plans": .array(before), "after": .array(after)]
        undo["metric"] = exercise["metric"]
        undo["priorType"] = priorType
        undo["nextExerciseId"] = session.nextExerciseId.map(RecordValue.string)
        try removeUndo(session.undoSequence)
        try saveUndo(RecordValue.object(undo).jsonData())
    }

    // Check at sync commit and at the tap. Snapshots also validate a saved
    // type edit before offering undo on a reopened workout.
    func currentUndo(_ session: inout WorkoutSession, program: TrainingProgram? = nil) throws -> RecordValue? {
        guard let sequence = session.undoSequence else { return nil }
        let data = try db.first("SELECT data FROM undo WHERE owner = ? AND space = ? AND sequence = ?",
                                space.bindings + [.integer(sequence)], read: { $0.blob(0) })
        if let data {
            let undo = try RecordValue(json: data)
            if try undoStillApplies(undo, session: session, program: program) { return undo }
        }
        try removeUndo(sequence)
        session.undoSequence = nil
        session.revision = version
        try setActiveSession(JSONEncoder().encode(session))
        return nil
    }

    private func undoStillApplies(_ undo: RecordValue, session: WorkoutSession,
                                  program: TrainingProgram?) throws -> Bool {
        let log = undo["log"]
        guard log["programId"].key == RecordKey(session.programId),
              let stored = try record(.setLogs, key: log.id),
              try RecordValue(json: Data(stored.payload.utf8)) == log,
              let plans = undo["plans"].elements else { return false }
        if undo.has("priorType") {
            // Restoring the type re-stamps the log. A different ID may now
            // win this slot even though the edited row itself is unchanged.
            let full = try program ?? trainingProgram(RecordKey(session.programId))
            guard let slot = log["setPlanId"].key, session.day(in: full).logs[slot] == log else { return false }
        }
        if let exercise = log["exerciseId"].key, let stored = try record(.exercises, key: exercise),
           stored.deletedAt == nil {
            let metric = try RecordValue(json: Data(stored.payload.utf8))["metric"]
            // Before reps-only support every recorded set was weighted.
            guard metric == (undo.fields?["metric"] ?? "weight_reps") else { return false }
        }
        // Older undo entries have no post-images. They remain usable only
        // when the undo would not write back a saved plan.
        guard let after = undo["after"].elements else { return plans.isEmpty }
        let ids = Set(after.map(\.id))
        guard plans.allSatisfy({ ids.contains($0.id) }) else { return false }
        for plan in after {
            try Task.checkCancellation()
            guard let row = try record(.setPlans, key: plan.id),
                  try RecordValue(json: Data(row.payload.utf8)) == plan else { return false }
        }
        return true
    }

    public func undoLastSet(sequence: Int64, _ stamp: TrainingWrite) throws {
        guard var session = try session(), session.undoSequence == sequence,
              let undo = try currentUndo(&session), let plans = undo["plans"].elements else { return }
        try session.day(in: workoutProgram(session)).requirePhoneLogging()
        let log = undo["log"]
        if let previous = undo.fields?["priorType"] {
            try revise(.setLogs, log, stamp.draftEdit) { $0["type"] = previous == .null ? nil : previous }
        } else {
            try revise(.setLogs, log, stamp) { $0["deletedAt"] = stamp.time }
        }
        // The log remains undoable. Re-stamping a saved plan would turn
        // a derived value into a newer write than an observed manual goal.
        let id = RecordKey(session.programId)
        if try !deferRegeneration(id, editingWeek: session.week) {
            for plan in plans {
                try revise(.setPlans, plan, stamp) { fields in
                    if !plan.has("updatedAt") { fields["deletedAt"] = stamp.time }
                }
            }
            try regenerate(id, stamp)
        }
        try removeUndo(sequence)
        if !undo.has("priorType") {
            session.rest = nil
            session.interval = nil
            session.nextExerciseId = undo["nextExerciseId"].text
        }
        session.revision = version
        session.undoSequence = nil
        try setActiveSession(JSONEncoder().encode(session))
    }

    @discardableResult
    public func finishWorkout(_ stamp: TrainingWrite, target: WorkoutTarget? = nil,
                              skippingOpen: Bool = false) throws -> RecordValue? {
        if let target, target.space != space { throw StoreError.wrongSpace }
        guard let session = try session() else { return nil }
        if let target, target.revision != session.revision { throw StoreError.invalidRecord }
        if !skippingOpen {
            let day = try session.day(in: workoutProgram(session))
            guard day.next == nil, !day.plans.isEmpty else { throw StoreError.invalidRecord }
        }
        let times = session.stopwatch.finish(at: stamp.at)
        return try finish(session, times, stamp, early: skippingOpen)
    }

    public func finishWorkout(_ stamp: TrainingWrite, correcting request: DurationCorrection, activeMs: Int64) throws {
        guard let session = try session() else { return }
        // Rest may expire while the correction sheet is open. It does not
        // change the stopwatch, workout identity or reviewed open sets.
        var reviewed = request.session
        reviewed.rest = session.rest
        guard request.space == space, reviewed == session,
              (0...WorkoutTimes.maxActive).contains(activeMs) else { throw StoreError.invalidRecord }
        let duration = Double(activeMs)
        let start = request.needsNewStart ? request.times.endedAt - duration : request.times.startedAt
        guard start >= 0 else { throw StoreError.invalidRecord }
        _ = try finish(session, request.times.retimed(start: start, active: duration), stamp, early: request.finishingEarly)
    }

    private func finish(_ session: WorkoutSession, _ times: WorkoutTimes, _ stamp: TrainingWrite,
                        early: Bool) throws -> RecordValue {
        if let pause = session.pausedAt, pause > stamp.at, times.endedAt == Double(pause) {
            // A pause in the future cannot supply an end time. Keep the
            // finish tap and ask for an explicit duration before changing start.
            let proposal = WorkoutTimes(startedAt: Double(session.startedAt), endedAt: Double(stamp.at),
                                        activeMs: Double(session.stopwatch.activeMs(at: stamp.at)))
            throw DurationCorrection(space: space, session: session, times: proposal, finishingEarly: early)
        }
        if times.problem(at: Double(stamp.at)) != nil {
            if times.endedAt < times.startedAt || times.activeMs > Double(WorkoutTimes.maxActive) {
                throw DurationCorrection(space: space, session: session, times: times, finishingEarly: early)
            }
            throw StoreError.invalidRecord
        }
        // finishDay writes skips in primary key order, even in a superset.
        let full = try workoutProgram(session)
        let logged = Set(full.progress.logs.map { $0["setPlanId"] })
        for plan in full.progress.plansFor(day: RecordKey(session.dayId), week: session.week)
        where !logged.contains(plan["id"]) {
            _ = try insertSkip(plan, stamp)
        }
        try regenerate(full.program.id, stamp)
        var fields = times.fields
        fields["programId"] = .string(session.programId)
        fields["dayId"] = .string(session.dayId)
        fields["week"] = .integer(Int64(session.week))
        let workout = stamp.newRow(fields)
        try insert(.workouts, workout)
        try removeUndo(session.undoSequence)
        try setActiveSession(nil)
        return workout
    }
}
