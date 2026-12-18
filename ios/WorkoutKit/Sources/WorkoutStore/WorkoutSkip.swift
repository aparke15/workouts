import Foundation
import WorkoutDomain

public enum WorkoutSkipAction: Sendable {
    case skip(program: RecordKey, day: RecordKey, week: Int)
    case unskip(program: RecordKey, day: RecordKey, week: Int)
    case undo(WorkoutSkipReceipt)
}

/// In-memory only. The post-write lineup pins Undo to this connection,
/// generation and revision. Relaunch uses the durable skips, not the receipt.
public struct WorkoutSkipReceipt: Sendable, Identifiable {
    public let id = UUID()
    public let name: String
    public let partial, skipped: Bool
    fileprivate let after: ProgramLineup
    fileprivate let logs, plans: [RecordValue]
}

extension StoreCommand {
    private func checkSkip(_ review: ProgramLineup) throws {
        guard space.owner == .anonymous, space.id == ShownSpace.local.id else { throw StoreError.wrongSpace }
        try checkSetup(review)
        guard snapshotRevision == version - 1 else { throw ProgramScheduleError.stale }
    }

    /// Unskip every live skip, including duplicate phone logs and removed
    /// sets, but never touch a completed set, even a nonwinning sibling.
    private func clearSkips(_ full: TrainingProgram, day: RecordKey, week: Int,
                            _ stamp: TrainingWrite) throws -> [RecordValue] {
        let ids = Set(full.progress.exercises.filter { $0["dayId"].key == day }.map { $0["id"] })
        let logs = try liveRows(.setLogs, program: full.program.id).filter {
            $0["week"].int == week && $0["done"] == false && ids.contains($0["exerciseId"])
        }
        guard !logs.isEmpty else { throw ProgramScheduleError.stale }
        for row in logs {
            try revise(.setLogs, row, stamp) { $0["deletedAt"] = stamp.time }
        }
        return logs
    }

    private func reopen(_ program: RecordKey, day: RecordKey, week: Int, reviewing review: ProgramLineup,
                        _ stamp: TrainingWrite) throws -> [RecordValue] {
        guard review.schedule.current.contains(where: { $0.id == program }) else { throw ProgramScheduleError.stale }
        let full = try editable(program)
        guard full.progress.skipState(day: day, week: week) == .skipped(canReopen: true)
        else { throw ProgramScheduleError.stale }
        return try clearSkips(full, day: day, week: week, stamp)
    }

    /// Reopen and start together. If regenerated plans can't be logged,
    /// neither the removed skips nor a running session may commit.
    public func startSkippedWorkout(program: RecordKey, day: RecordKey, week: Int,
                                    reviewing review: ProgramLineup, _ stamp: TrainingWrite) throws {
        try checkSkip(review)
        _ = try reopen(program, day: day, week: week, reviewing: review, stamp.draftEdit)
        try regenerate(program, stamp.draftEdit, protectForeignSlots: true)
        guard try trainingProgram(program).day(day, week: week).next != nil else { throw ProgramScheduleError.stale }
        try checkDraftBackup(stamp)
        try startWorkout(program: program, day: day, week: week, stamp)
    }

    public func changeWorkoutSkip(_ action: WorkoutSkipAction, reviewing review: ProgramLineup,
                                  _ stamp: TrainingWrite) throws -> TrainingSnapshot {
        try checkSkip(review)
        let edit = stamp.draftEdit
        let program, day: RecordKey
        let partial, skipped: Bool
        var logs = [RecordValue]()
        switch action {
        case let .skip(id, key, week):
            guard review.schedule.current.contains(where: { $0.id == id }) else { throw ProgramScheduleError.stale }
            let full = try editable(id)
            guard case .open(let started) = full.progress.skipState(day: key, week: week)
            else { throw ProgramScheduleError.stale }
            program = id
            day = key
            partial = started
            skipped = true
            let logged = Set(full.progress.logs.map { $0["setPlanId"] })
            for plan in full.progress.plansFor(day: key, week: week) where !logged.contains(plan["id"]) {
                try Task.checkCancellation()
                let added = try insertSkip(plan, edit)
                logs.append(["id": added["id"]])
            }
        case let .unskip(id, key, week):
            logs = try reopen(id, day: key, week: week, reviewing: review, edit)
            program = id
            day = key
            partial = false
            skipped = false
        case .undo(let receipt):
            try checkLineup(receipt.after)
            try undoSkipRows(.setLogs, receipt.logs, edit)
            try undoSkipRows(.setPlans, receipt.plans, edit)
            try checkDraftBackup(stamp)
            return try trainingSnapshot()
        }

        // The generator already records the original plans, including ID-only
        // markers for newly created slots. Undo must also restore frozen goals.
        let plans = try regenerate(program, edit, protectForeignSlots: true)
        try checkDraftBackup(stamp)
        var result = try trainingSnapshot()
        guard let after = result.lineup,
              let full = result.currentPrograms.first(where: { $0.program.id == program }),
              let row = full.progress.days.first(where: { $0.id == day }) else { throw ProgramScheduleError.stale }
        result.workoutSkip = WorkoutSkipReceipt(
            name: row["name"].text ?? "Workout", partial: partial, skipped: skipped,
            after: after, logs: logs, plans: plans
        )
        return result
    }

    private func undoSkipRows(_ kind: RecordKind, _ originals: [RecordValue], _ stamp: TrainingWrite) throws {
        for original in originals {
            guard let record = try record(kind, key: original.id) else { throw ProgramScheduleError.stale }
            let current = try RecordValue(json: Data(record.payload.utf8))
            guard var fields = original.fields else { throw StoreError.invalidRecord }
            if !original.has("updatedAt") {
                try revise(kind, current, stamp) { $0["deletedAt"] = stamp.time }
            } else {
                fields["updatedAt"] = stamp.version(after: current["updatedAt"])
                try write(kind, .object(fields))
            }
        }
    }
}
