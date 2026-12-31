import Foundation
import WorkoutDomain

/// Compare the whole reviewed row because two edits can share a timestamp.
public struct FinishedWorkout: Sendable, Identifiable {
    fileprivate let space: ShownSpace
    public let row: RecordValue
    public var id: RecordKey { row.id }
}

public struct WorkoutHistory: Sendable {
    public let days: [(String, [RecordValue])]
    public let workouts: [RecordKey: FinishedWorkout]
    public let weekly: WeeklyProgress
    public let muscles: MuscleHistory
    public let exerciseHistories: [RepsHistory]
    public var repsOnly: [RepsHistory] { exerciseHistories.filter(\.includesRepsOnly) }
}

public enum HistoryError: Error, Equatable {
    case gone, changed, invalidTimes(String)
}

extension StoreCommand {
    /// Read only on opening history or committing a history change. Deleted
    /// exercises and days can still name live logs. trainingByDay applies the
    /// live program, workout and set filters and the web ordering rules.
    public func workoutHistory(_ dates: LocalDates) throws -> WorkoutHistory {
        try checkReadable()
        let workouts = try historyRows(.workouts)
        let programs = try historyRows(.programs), exercises = try historyRows(.exercises), logs = try historyRows(.setLogs)
        let days = try dates.trainingByDay(programs: programs, days: historyRows(.days),
                                           exercises: exercises, workouts: workouts, logs: logs)
        let visible = Set(days.flatMap { $0.1.compactMap { $0["workoutId"].key } })
        var targets = [RecordKey: FinishedWorkout]()
        for row in workouts where visible.contains(row.id) {
            targets[row.id] = FinishedWorkout(space: space, row: row)
        }
        let live = Dictionary(uniqueKeysWithValues: programs.filter { !$0.has("deletedAt") }.map { ($0.id, $0) })
        let programsInScope = Set(live.keys)
        let winners = RepsHistory.completedLogs(logs, programs: programsInScope)
        return WorkoutHistory(days: days, workouts: targets,
                              weekly: WeeklyProgress(dates: dates, live: programsInScope, workouts: workouts, completed: winners),
                              muscles: MuscleHistory(dates: dates, exercises: exercises, completed: winners,
                                                     library: try ExerciseLibrary.builtIn.merging(sharedEntries())),
                              exerciseHistories: RepsHistory.histories(live: live, exercises: exercises, winners: winners))
    }

    /// Workouts on each day of the week around `now`, Sunday first, as the
    /// calendar counts them. The Workout tab reads this whenever it opens, so
    /// it skips older sets. A kept program's copies can count a set under its
    /// original's date, so with any copies every set is read.
    public func weekWorkouts(at now: Int64, _ dates: LocalDates) throws -> [Int] {
        try checkReadable()
        let start = dates.weekStart(now)
        let copies = try db.rows("""
            SELECT 1 FROM records WHERE owner = ? AND space = ? AND kind = 'setLogs'
            AND id >= 'devcopy-' AND id < 'devcopy.' LIMIT 1
            """, space.bindings) { _ in true }
        let days = try dates.trainingByDay(programs: historyRows(.programs), days: [], exercises: historyRows(.exercises),
                                           workouts: historyRows(.workouts),
                                           logs: historyRows(.setLogs, from: copies.isEmpty ? start : nil))
        let counts = Dictionary(uniqueKeysWithValues: days.map { ($0.0, $0.1.count) })
        return dates.week(from: start).map { counts[dates.dayKey($0)] ?? 0 }
    }

    /// `from` leaves out sets dated before it, and workouts started before it.
    func historyRows(_ kind: RecordKind, from: Int64? = nil) throws -> [RecordValue] {
        let from = from.map(Value.integer) ?? .null
        return try db.rows("""
            SELECT payload FROM records WHERE owner = ? AND space = ? AND kind = ? AND (? IS NULL OR history_at >= ?)
            """, space.bindings + [.text(kind.rawValue), from, from]) { row in
            guard let payload = row.text(0) else { throw StoreError.invalidRecord }
            let value = try RecordValue(json: Data(payload.utf8))
            guard kind.isValid(value) else { throw StoreError.invalidRecord }
            return value
        }.sorted { $0.id < $1.id }
    }

    private func checkedWorkout(_ target: FinishedWorkout) throws -> RecordValue {
        guard target.space == space else { throw StoreError.wrongSpace }
        guard let stored = try record(.workouts, id: target.id.requireString()), stored.deletedAt == nil
        else { throw HistoryError.gone }
        let current = try RecordValue(json: Data(stored.payload.utf8))
        guard current == target.row else { throw HistoryError.changed }
        guard let programID = current["programId"].text,
              let program = try record(.programs, id: programID), program.deletedAt == nil
        else { throw HistoryError.gone }
        return current
    }

    @discardableResult
    public func updateWorkoutTimes(_ target: FinishedWorkout, change: RecordValue,
                                   _ stamp: TrainingWrite) throws -> RecordValue {
        let row = try checkedWorkout(target)
        guard let original = WorkoutTimes(workout: row), var fields = row.fields,
              let changes = change.fields, !changes.isEmpty,
              changes.allSatisfy({ original.fields[$0.key] != nil && $0.value.number != nil })
        else { throw StoreError.invalidRecord }
        let times = original.applying(change)
        if let problem = times.problem(at: Double(stamp.at)) { throw HistoryError.invalidTimes(problem) }
        fields.merge(times.fields) { _, new in new }
        fields["updatedAt"] = stamp.time
        let updated = RecordValue.object(fields)
        try write(.workouts, updated)
        return updated
    }

    public func deleteWorkout(_ target: FinishedWorkout, _ stamp: TrainingWrite) throws {
        try revise(.workouts, checkedWorkout(target), stamp) { $0["deletedAt"] = stamp.time }
    }
}
