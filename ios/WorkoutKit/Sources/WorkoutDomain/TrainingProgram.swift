/// Inputs the offline logger can capture.
public enum PhoneMetric: String, Sendable {
    case weighted = "weight_reps"
    case repsOnly = "reps_only"
    case time
    case interval

    /// Submitted by both program and one-off forms after input validation.
    public func exerciseInput(name: String, sets: Int, range: String, restSeconds: Int64,
                              unit: String, increment: Double?, progression: String,
                              startWeight: Double?, repsPerSide: Bool?, lastSet: String, notes: String,
                              timer: RecordValue? = nil, bar: String? = nil) -> RecordValue {
        let step = increment.flatMap { $0 <= 1000 ? $0 : nil } ?? (unit == "kg" ? 2.5 : 5)
        var fields: RecordValue.Fields = [
            "name": .string(name), "metric": .string(rawValue), "defaultSets": .integer(Int64(sets)),
            "repRange": .string(range), "restSeconds": .integer(restSeconds),
            "progression": ["unit": .string(unit), "increment": .numeric(step), "type": .string(progression)],
        ]
        switch self {
        case .interval:
            fields["timer"] = timer
            if let timer, let parsed = IntervalTimer(timer) {
                let description = parsed.describe(timer)
                fields["repRange"] = .stringUnits(RecordKey(utf16: Array(description.utf16.prefix(40))))
            }
        case .weighted:
            fields["startWeight"] = startWeight.map(RecordValue.numeric)
            fields["bar"] = bar.map(RecordValue.string)
        case .repsOnly, .time:
            if let repsPerSide { fields["perSide"] = ["amount": .bool(repsPerSide)] }
        }
        if let type = SetRules.lastSetFor(rawValue, lastSet) { fields["lastSet"] = .string(type) }
        if !notes.isEmpty { fields["notes"] = .string(notes) }
        return .object(fields)
    }
}

extension RecordValue {
    public var phoneMetric: PhoneMetric? { self["metric"].text.flatMap(PhoneMetric.init) }
}

/// A live program as seen by training commands. Keep primary key order for
/// ties and for recommendation summaries, as in repo.loadProgram.
public struct TrainingProgram: Sendable {
    public let program: RecordValue
    public let progress: ProgramProgress
    public let allPlans: [RecordValue]

    public init(program: RecordValue, days: [RecordValue], exercises: [RecordValue],
                plans: [RecordValue], logs: [RecordValue]) {
        self.program = program
        let weeks = program["weeks"].int ?? 1
        let days = days.sorted { $0.order < $1.order }
        let dayIDs = Set(days.map(\.id))
        let exercises = exercises.filter { dayIDs.contains($0["dayId"].key ?? "") }
        let byID = Dictionary(uniqueKeysWithValues: exercises.map { ($0.id, $0) })
        allPlans = plans
        let visible = plans.filter { plan in
            guard let exercise = byID[plan["exerciseId"].key ?? ""], let week = plan["week"].int else { return false }
            return week >= (exercise["activeFromWeek"].int ?? 1) && week <= (exercise["activeUntilWeek"].int ?? weeks)
        }
        let live = logs.filter { byID[$0["exerciseId"].key ?? ""] != nil }
        let latest = Dictionary(live.map { ($0["setPlanId"], $0) }, uniquingKeysWith: { a, b in
            (a["updatedAt"].number ?? 0, a.id) > (b["updatedAt"].number ?? 0, b.id) ? a : b
        })
        progress = ProgramProgress(weeks: weeks, days: days, exercises: exercises, plans: visible,
                                   logs: live.filter { latest[$0["setPlanId"]]?.id == $0.id })
    }

    public func lastWeight(for exercise: RecordKey) -> Double? {
        progress.logs.filter {
            $0["exerciseId"].key == exercise && $0["done"] == true
                && SetRules.judged($0["type"].text) && $0["actualWeight"].number != nil
        }.max { ($0["date"].number ?? 0) < ($1["date"].number ?? 0) }?["actualWeight"].number
    }

    public var recommendations: [RecordValue] {
        Recommendations.forProgram(days: progress.days, source: progress.exercises,
                                   finished: progress.exercises, logs: progress.logs)
    }

    public func day(_ id: RecordKey, week: Int, nextExercise: RecordKey? = nil) -> TrainingDay {
        TrainingDay(progress: progress, day: id, week: week, nextExercise: nextExercise)
    }
}

public struct TrainingDay: Sendable, Equatable {
    public let exercises, plans: [RecordValue]
    public let labels: [RecordKey: String]
    public let logs: [RecordKey: RecordValue]

    public let next: RecordValue?

    /// Only exercises with visible plans in this day and week participate.
    public var supportsPhoneLogging: Bool {
        exercises.allSatisfy { $0.phoneMetric != nil }
    }

    init(progress: ProgramProgress, day: RecordKey, week: Int, nextExercise: RecordKey?) {
        exercises = progress.sortedExercises(day: day, week: week)
        labels = Supersets.labels(exercises)
        let sets = progress.plansFor(day: day, week: week).sorted {
            ($0["setNumber"].int ?? 0) < ($1["setNumber"].int ?? 0)
        }
        let byExercise = Dictionary(grouping: sets) { $0["exerciseId"] }
        // A replacement continues the planned exercise's column in later
        // rounds. Keep each exercise and its own set numbers for afterSet,
        // labels and history, including when a replacement is swapped again.
        plans = Supersets.groups(exercises).flatMap { group -> [RecordValue] in
            var columns = [[RecordValue]]()
            var previous: RecordKey?
            for exercise in group {
                let planned = exercise["swapOf"].key ?? exercise.id
                if previous != planned { columns.append([]) }
                columns[columns.count - 1] += byExercise[exercise["id"]] ?? []
                previous = planned
            }
            return (0..<(columns.map(\.count).max() ?? 0)).flatMap { i in
                columns.compactMap { i < $0.count ? $0[i] : nil }
            }
        }
        let ids = Set(sets.map(\.id))
        let logged = Dictionary(uniqueKeysWithValues: progress.logs.compactMap { log -> (RecordKey, RecordValue)? in
            guard let id = log["setPlanId"].key, ids.contains(id) else { return nil }
            return (id, log)
        })
        logs = logged
        // The logger follows the web decision even for out-of-order sets.
        // Old sessions and a removed or exhausted destination use round order.
        let open = plans.lazy.filter { logged[$0.id] == nil }
        next = nextExercise.flatMap { id in open.first { $0["exerciseId"].key == id } } ?? open.first
    }

    public var workCount: Int {
        logs.values.filter { $0["done"] == true && $0["type"] != "warmup" }.count
    }

    public func previousWeight(for plan: RecordValue) -> Double? {
        guard let prior = plans.last(where: {
            $0["exerciseId"] == plan["exerciseId"] && ($0["setNumber"].int ?? 0) < (plan["setNumber"].int ?? 0)
        }) else { return nil }
        if let log = logs[prior.id], log["done"] == true, let weight = log["actualWeight"].number { return weight }
        return Goals.effective(prior)["weight"].number
    }

    public func canAppendDrop(to exercise: RecordValue) -> Bool {
        nextDropSetNumber(for: exercise) != nil
    }

    // Removing a logged set archives its plan without renumbering the
    // remaining sets. Frozen weeks append after the highest live number.
    package func nextDropSetNumber(for exercise: RecordValue) -> Int? {
        guard exercise.phoneMetric == .weighted, exercise.id.string != nil else { return nil }
        let sets = plans.filter { $0["exerciseId"] == exercise["id"] }
        guard let week = sets.first?["week"].int, sets.count < Limits.sets,
              sets.count == exercise.setCount(week: week) else { return nil }
        var numbers = Set<Int>()
        for plan in sets {
            guard logs[plan.id] != nil, let number = plan["setNumber"].int,
                  (1..<Limits.sets).contains(number), numbers.insert(number).inserted else { return nil }
        }
        return numbers.max().map { $0 + 1 }
    }

    public func afterSet(_ plan: RecordValue, done: Bool = true) -> RecordValue {
        Supersets.afterSet(day: exercises, plans: plans, logged: Set(logs.keys), plan: plan, done: done)
    }
}
