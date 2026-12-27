/// Inputs are live records, with at most one log per plan (progress.ts).
public struct ProgramProgress: Sendable {
    public let weeks: Int
    public let days, exercises, plans, logs: [RecordValue]
    public let currentWeek: Int
    public let completedWeeks: Set<Int>
    /// The last week may be finished while an earlier week is still open.
    public var finalWeekComplete: Bool { completedWeeks.contains(weeks) }

    public init(weeks: Int, days: [RecordValue], exercises: [RecordValue], plans: [RecordValue], logs: [RecordValue]) {
        self.weeks = weeks
        self.days = days
        self.exercises = exercises
        self.plans = plans
        self.logs = logs

        // The same snapshot drives the workout cards and the whole week
        // picker. Compute both answers once, even for a 104-week program.
        let visibleDays = Set(days.map { $0["id"] })
        let visibleExercises = Set(exercises.filter { visibleDays.contains($0["dayId"]) }.map { $0["id"] })
        let logged = Set(logs.map { $0["setPlanId"] })
        var planned = Set<Int>(), visible = Set<Int>(), open = Set<Int>()
        for plan in plans {
            guard let week = plan["week"].int, week > 0, week <= weeks else { continue }
            planned.insert(week)
            guard visibleExercises.contains(plan["exerciseId"]) else { continue }
            visible.insert(week)
            if !logged.contains(plan["id"]) { open.insert(week) }
        }
        // Progress checks for any plan before testing the live days. A
        // checkmark also requires visible work, so a notes-only week is blank.
        currentWeek = (1...max(1, weeks)).first { !planned.contains($0) || open.contains($0) } ?? max(1, weeks)
        completedWeeks = visible.subtracting(open)
    }

    public func plansFor(day: RecordKey, week: Int) -> [RecordValue] {
        let ids = Set(exercises.filter { $0["dayId"] == .stringUnits(day) }.map { $0["id"] })
        return plans.filter { $0["week"].int == week && ids.contains($0["exerciseId"]) }
    }
    public func sortedExercises(day: RecordKey, week: Int) -> [RecordValue] {
        let ids = Set(plansFor(day: day, week: week).map { $0["exerciseId"] })
        return exercises.filter { $0["dayId"] == .stringUnits(day) && ids.contains($0["id"]) }.sorted {
            $0.order < $1.order
        }
    }
    public func complete(day: RecordKey, week: Int) -> Bool {
        let logged = Set(logs.map { $0["setPlanId"] })
        return plansFor(day: day, week: week).allSatisfy { logged.contains($0["id"]) }
    }
    public func nextDay(week: Int) -> RecordValue? {
        days.sorted { $0.order < $1.order }.first { !complete(day: $0.id, week: week) }
    }
    public func frozenWeeks(for exercise: RecordKey, current: Int) -> Set<Int> {
        Set(1..<max(1, current)).union(
            logs.filter { $0["exerciseId"] == .stringUnits(exercise) }.compactMap { $0["week"].int })
    }
}
