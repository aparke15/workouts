import Foundation
import WorkoutDomain

public struct WorkoutSession: Codable, Sendable, Equatable {
    public let programId, dayId: String
    public let week: Int
    public let startedAt: Int64
    public var pausedAt: Int64?
    public var pausedMs: Int64 = 0
    public var rest: WorkoutRest?

    public var runningRest: WorkoutRest? {
        guard pausedAt == nil, let rest, !rest.isExpired else { return nil }
        return rest
    }

    public var stopwatch: WorkoutStopwatch {
        WorkoutStopwatch(startedAt: startedAt, pausedAt: pausedAt, pausedMs: pausedMs)
    }

    // A local reference, never exported. An old undo tap cannot undo another set.
    public var undoSequence: Int64?
    // Nil for workouts saved before W3. Timer expiry alone does not invalidate an editor.
    var revision: Int64?
}

/// A proposed finish, never a persisted change. Keep the end at the original
/// tap even if the user spends time correcting the active duration.
public struct DurationCorrection: Error, Sendable, Identifiable {
    fileprivate let space: ShownSpace
    fileprivate let session: WorkoutSession
    public let times: WorkoutTimes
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
}

public struct TrainingSnapshot: Sendable {
    public let target: WorkoutTarget?
    public let program: TrainingProgram?
    public let session: WorkoutSession?
    public var workout: TrainingDay? {
        guard let session else { return nil }
        return program?.day(RecordKey(session.dayId), week: session.week)
    }
}

extension StoreCommand {
    func session() throws -> WorkoutSession? {
        try activeSession().map { try JSONDecoder().decode(WorkoutSession.self, from: $0) }
    }

    public func trainingSnapshot() throws -> TrainingSnapshot {
        let session = try session()
        let id = try session.map { RecordKey($0.programId) } ?? activeProgramID()
        return try TrainingSnapshot(
            target: session.map { WorkoutTarget(space: space, revision: $0.revision) },
            program: id.map { try trainingProgram($0) }, session: session)
    }

    public func startWorkout(program id: RecordKey, day: RecordKey, week: Int, _ stamp: TrainingWrite) throws {
        let full = try editable(id)
        guard try activeProgramID() == id, full.day(day, week: week).next != nil else {
            throw StoreError.invalidRecord
        }
        let session = try WorkoutSession(programId: id.requireString(), dayId: day.requireString(),
                                         week: week, startedAt: stamp.at, revision: version)
        try setActiveSession(JSONEncoder().encode(session))
    }

    public func pauseWorkout(_ stamp: TrainingWrite) throws {
        guard var session = try session(), session.pausedAt == nil else { return }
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

    func removeUndo(_ sequence: Int64?) throws {
        if let sequence {
            try db.execute("DELETE FROM undo WHERE owner = ? AND space = ? AND sequence = ?",
                           space.bindings + [.integer(sequence)])
        }
    }

    public func logSet(plan: RecordKey, weight: Double, reps: Int, _ stamp: TrainingWrite) throws {
        try recordSet(plan: plan, actual: (weight, reps), stamp)
    }

    public func skipSet(plan: RecordKey, _ stamp: TrainingWrite) throws {
        try recordSet(plan: plan, actual: nil, stamp)
    }

    private func recordSet(plan: RecordKey, actual: (weight: Double, reps: Int)?, _ stamp: TrainingWrite) throws {
        guard var session = try session(), session.pausedAt == nil else { throw StoreError.invalidRecord }
        let id = RecordKey(session.programId)
        let day = try trainingProgram(id).day(RecordKey(session.dayId), week: session.week)
        // Bind the tap to the open set the user saw. A stale submission must
        // never log the next set or replace one already committed.
        guard let row = day.next, row.id == plan else { throw StoreError.invalidRecord }
        var fields: RecordValue.Fields = [
            "programId": row["programId"], "exerciseId": row["exerciseId"], "setPlanId": row["id"],
            "week": row["week"], "date": stamp.time, "done": .bool(actual != nil),
        ]
        if let actual {
            fields["actualWeight"] = .numeric(actual.weight)
            fields["actualReps"] = .integer(Int64(actual.reps))
        }
        let log = stamp.newRow(fields)
        try insert(.setLogs, log)
        let before = try regenerate(id, stamp)
        let undo: RecordValue = ["log": log, "plans": .array(before)]
        try removeUndo(session.undoSequence)
        try saveUndo(undo.jsonData())
        session.rest = WorkoutRest.after(day.afterSet(row, done: actual != nil)["rest"],
                                         replacing: session.rest, at: stamp.at, sequence: version)
        session.revision = version
        session.undoSequence = version
        try setActiveSession(JSONEncoder().encode(session))
    }

    public func undoLastSet(sequence: Int64, _ stamp: TrainingWrite) throws {
        guard var session = try session(), session.undoSequence == sequence else { return }
        guard let data = try db.first("SELECT data FROM undo WHERE owner = ? AND space = ? AND sequence = ?",
                                      space.bindings + [.integer(sequence)], read: { $0.blob(0) })
        else { throw StoreError.invalidRecord }
        let undo = try RecordValue(json: data)
        let log = undo["log"]
        guard log["programId"].key == RecordKey(session.programId),
              let stored = try record(.setLogs, id: log.id.requireString()),
              try RecordValue(json: Data(stored.payload.utf8)) == log,
              let plans = undo["plans"].elements else { throw StoreError.invalidRecord }
        try revise(.setLogs, log, stamp) { $0["deletedAt"] = stamp.time }
        for plan in plans {
            try revise(.setPlans, plan, stamp) { fields in
                if !plan.has("updatedAt") { fields["deletedAt"] = stamp.time }
            }
        }
        try regenerate(RecordKey(session.programId), stamp)
        try removeUndo(sequence)
        session.rest = nil
        session.revision = version
        session.undoSequence = nil
        try setActiveSession(JSONEncoder().encode(session))
    }

    /// W1 ends a fully logged day. Finishing early will also need skip records.
    public func finishWorkout(_ stamp: TrainingWrite) throws {
        guard let session = try session() else { return }
        let times = session.stopwatch.finish(at: stamp.at)
        try finish(session, times, stamp)
    }

    public func finishWorkout(_ stamp: TrainingWrite, correcting request: DurationCorrection, activeMs: Int64) throws {
        guard let session = try session() else { return }
        guard request.space == space, request.session == session,
              (0...WorkoutTimes.maxActive).contains(activeMs) else { throw StoreError.invalidRecord }
        let duration = Double(activeMs)
        let start = request.needsNewStart ? request.times.endedAt - duration : request.times.startedAt
        guard start >= 0 else { throw StoreError.invalidRecord }
        try finish(session, request.times.retimed(start: start, active: duration), stamp)
    }

    private func finish(_ session: WorkoutSession, _ times: WorkoutTimes, _ stamp: TrainingWrite) throws {
        let day = try trainingProgram(RecordKey(session.programId)).day(RecordKey(session.dayId), week: session.week)
        guard day.next == nil else { throw StoreError.invalidRecord }
        if let pause = session.pausedAt, pause > stamp.at, times.endedAt == Double(pause) {
            // A pause in the future cannot supply an end time. Keep the
            // finish tap and ask for an explicit duration before changing start.
            let proposal = WorkoutTimes(startedAt: Double(session.startedAt), endedAt: Double(stamp.at),
                                        activeMs: Double(session.stopwatch.activeMs(at: stamp.at)))
            throw DurationCorrection(space: space, session: session, times: proposal)
        }
        if times.problem(at: Double(stamp.at)) != nil {
            if times.endedAt < times.startedAt || times.activeMs > Double(WorkoutTimes.maxActive) {
                throw DurationCorrection(space: space, session: session, times: times)
            }
            throw StoreError.invalidRecord
        }
        var fields = times.fields
        fields["programId"] = .string(session.programId)
        fields["dayId"] = .string(session.dayId)
        fields["week"] = .integer(Int64(session.week))
        try insert(.workouts, stamp.newRow(fields))
        try removeUndo(session.undoSequence)
        try setActiveSession(nil)
    }
}
