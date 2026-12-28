import Foundation
import WorkoutDomain

/// Optional, device-local active-session data. The exact row images keep a
/// timer from following a reused slot or a changed prescription across launch.
public struct WorkoutInterval: Codable, Equatable, Sendable {
    private var planData, exerciseData: Data
    public let countdown: Int
    public private(set) var run: IntervalRun?
    public private(set) var draft: IntervalActual

    init(plan: RecordValue, exercise: RecordValue, countdown: Int, draft: IntervalActual, at: Int64) throws {
        planData = try plan.jsonData()
        exerciseData = try exercise.jsonData()
        self.countdown = countdown
        self.draft = draft
        run = IntervalRun(at: at)
    }

    func matches(_ day: TrainingDay) -> Bool {
        guard let plan = day.next, let exercise = day.exercises.first(where: { $0["id"] == plan["exerciseId"] })
        else { return false }
        return (try? RecordValue(json: planData)) == plan && (try? RecordValue(json: exerciseData)) == exercise
    }

    func copied(using mapping: CopyMapping) throws -> Self {
        var copy = self
        copy.planData = try mapping.rewrite(RecordValue(json: planData), .setPlans).jsonData()
        copy.exerciseData = try mapping.rewrite(RecordValue(json: exerciseData), .exercises).jsonData()
        return copy
    }

    /// Undo restores rows with newer timestamps. Keep an unlogged result
    /// only when the original prescription is otherwise identical. Never
    /// restart a clock or bind the result to a replacement exercise.
    func restored(in day: TrainingDay) throws -> WorkoutInterval? {
        guard run == nil, let plan = day.next,
              let exercise = day.exercises.first(where: { $0["id"] == plan["exerciseId"] }) else { return nil }
        func unchanged(_ data: Data, _ row: RecordValue) throws -> Bool {
            guard var old = try RecordValue(json: data).fields else { return false }
            old["updatedAt"] = row.fields?["updatedAt"]
            return .object(old) == row
        }
        guard try unchanged(planData, plan), try unchanged(exerciseData, exercise) else { return nil }
        var result = self
        result.planData = try plan.jsonData()
        result.exerciseData = try exercise.jsonData()
        return result
    }

    mutating func update(_ command: IntervalCommand, timer: IntervalTimer, at now: Int64) throws {
        guard var run else { throw WorkoutInputError.staleSet }
        switch command {
        case .start: throw WorkoutInputError.staleSet
        case .control(let action):
            guard run.apply(action, timer: timer, at: now) else { throw WorkoutInputError.staleSet }
            self.run = run
        case .observeFinish:
            guard run.observeFinish(timer, at: now) else { throw WorkoutInputError.staleSet }
            self.run = run
        case .useResult:
            // A direct caller can observe and accept in the same command.
            // The runner checkpoints separately before enabling acceptance.
            let reading = run.reading(timer, at: now)
            guard reading.finished else { throw WorkoutInputError.staleSet }
            draft = draft.filling(from: run, at: reading)
            self.run = nil
        case .cancel:
            self.run = nil
        }
    }
}

public enum IntervalCommand: Sendable {
    case start(IntervalActual, countdown: Int? = nil)
    case control(IntervalRun.Action)
    case observeFinish
    case useResult
    case cancel
}

extension StoreCommand {
    /// Persist transitions including the first finish. Ordinary ticks need no SQL and
    /// returning a result to the editor never inserts a log.
    public func interval(_ command: IntervalCommand, target: WorkoutTarget, plan id: RecordKey,
                         at now: Int64) throws {
        var session: WorkoutSession
        do { session = try checkedSession(target) }
        catch StoreError.invalidRecord { throw WorkoutInputError.staleSet }
        let day = try session.day(in: workoutProgram(session))
        guard let plan = day.next, plan.id == id,
              let exercise = day.exercises.first(where: { $0["id"] == plan["exerciseId"] }),
              exercise.phoneMetric == .interval else { throw WorkoutInputError.staleSet }
        try target.checkSet(plan, exercise: exercise, plannedType: nil)
        if case .start(let draft, let delay) = command {
            guard session.interval?.run == nil, let timer = IntervalTimer(exercise["timer"]),
                  draft.isValid(for: timer) else { throw WorkoutInputError.staleSet }
            let countdown = try delay ?? countdownSeconds()
            guard IntervalTimer.countdownOptions.contains(countdown) else { throw WorkoutInputError.staleSet }
            session.interval = try WorkoutInterval(plan: plan, exercise: exercise, countdown: countdown,
                                                   draft: draft, at: now)
            session.rest = nil
        } else {
            guard var interval = session.interval, interval.matches(day),
                  let timer = IntervalTimer(exercise["timer"], countdown: interval.countdown)
            else { throw WorkoutInputError.staleSet }
            try interval.update(command, timer: timer, at: now)
            session.interval = interval
        }
        session.revision = version
        try setActiveSession(JSONEncoder().encode(session))
    }

    func countdownSeconds() throws -> Int {
        guard let settings = try settingsRow(), !settings.has("deletedAt") else { return 5 }
        return settings["countdown"].int ?? 5
    }
}
