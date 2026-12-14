/// Inputs are live records, with at most one log per plan (progress.ts).
public struct ProgramProgress: Sendable {
    public let weeks: Int
    public let days, exercises, plans, logs: [RecordValue]

    public init(weeks: Int, days: [RecordValue], exercises: [RecordValue], plans: [RecordValue], logs: [RecordValue]) {
        self.weeks = weeks
        self.days = days
        self.exercises = exercises
        self.plans = plans
        self.logs = logs
    }

    public func plansFor(day: String, week: Int) -> [RecordValue] {
        let ids = Set(exercises.filter { $0["dayId"].text == day }.map(\.id))
        return plans.filter { $0["week"].int == week && ids.contains($0["exerciseId"].text ?? "") }
    }
    public func sortedExercises(day: String, week: Int) -> [RecordValue] {
        let ids = Set(plansFor(day: day, week: week).compactMap { $0["exerciseId"].text })
        return exercises.filter { $0["dayId"].text == day && ids.contains($0.id) }.sorted { $0.order < $1.order }
    }
    public func complete(day: String, week: Int) -> Bool {
        let logged = Set(logs.compactMap { $0["setPlanId"].text })
        return plansFor(day: day, week: week).allSatisfy { logged.contains($0.id) }
    }
    public var currentWeek: Int {
        let planned = Set(plans.compactMap { $0["week"].int })
        for week in 1...max(1, weeks) {
            if !planned.contains(week) || days.contains(where: { !complete(day: $0.id, week: week) }) { return week }
        }
        return max(1, weeks)
    }
    public func nextDay(week: Int) -> RecordValue? {
        days.sorted { $0.order < $1.order }.first { !complete(day: $0.id, week: week) }
    }
    public func frozenWeeks(for exercise: String, current: Int) -> Set<Int> {
        Set(1..<max(1, current)).union(logs.filter { $0["exerciseId"].text == exercise }.compactMap { $0["week"].int })
    }
}
