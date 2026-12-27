/// A report over the same live rows and latest log per plan as the logger.
/// Swapped-out exercises with history remain visible on their original day.
public struct ProgramResults: Sendable {
    public struct Counts: Sendable {
        public private(set) var above = 0, at = 0, below = 0, skipped = 0, warmup = 0, drop = 0
        public var done: Int { above + at + below }
        public var percent: Int? {
            done == 0 ? nil : Int((Double(above + at) / Double(done) * 100).rounded())
        }

        fileprivate mutating func add(_ result: String) {
            switch result {
            case "above": above += 1
            case "at": at += 1
            case "below": below += 1
            case "skipped": skipped += 1
            case "warmup": warmup += 1
            case "drop": drop += 1
            default: break
            }
        }
    }

    public struct Top: Sendable {
        public let week: Int
        public let weight: Double
    }

    public struct Row: Identifiable, Sendable {
        public let exercise: RecordValue
        public var id: RecordKey { exercise.id }
        public let counts: Counts
        public let first, last: Top?
    }

    public struct Day: Identifiable, Sendable {
        public let day: RecordValue
        public var id: RecordKey { day.id }
        public let rows: [Row]
    }

    public let total: Counts
    public let planned, currentWeek, weeks: Int
    public let days: [Day]

    public init(_ full: TrainingProgram) {
        let progress = full.progress
        currentWeek = progress.currentWeek
        weeks = progress.weeks
        let plans = progress.plans.filter { ($0["week"].int ?? 0) <= progress.weeks }
        planned = plans.count
        let byID = Dictionary(uniqueKeysWithValues: plans.map { ($0.id, $0) })
        let byExercise = Dictionary(grouping: plans, by: { $0["exerciseId"] })
        let logs = Dictionary(grouping: progress.logs, by: { $0["exerciseId"] })
        let exercises = Dictionary(grouping: progress.exercises, by: { $0["dayId"] })
        var counts = Counts()
        days = progress.days.compactMap { day in
            guard let items = exercises[day["id"]] else { return nil }
            let rows = items.sorted { $0.order < $1.order }.map { exercise in
                let weeks = Dictionary(grouping: byExercise[exercise["id"]] ?? [], by: { $0["week"] })
                var row = Counts(), tops = [Int: Double]()
                for log in logs[exercise["id"]] ?? [] {
                    // A removed slot can still contribute to the weight
                    // comparison. Only visible plans have a goal to judge.
                    if log["done"] == true, SetRules.judged(log["type"].text),
                       let weight = log["actualWeight"].number, weight > 0, let week = log["week"].int {
                        tops[week] = max(tops[week] ?? 0, weight)
                    }
                    guard let key = log["setPlanId"].key, let plan = byID[key] else { continue }
                    let type = SetRules.typeOf(exercise, plan: plan, plans: weeks[plan["week"]] ?? [], log: log)
                    let result: String
                    if let type, !SetRules.judged(type) {
                        result = type
                    } else {
                        result = Goals.result(metric: exercise["metric"].text ?? "", goal: Goals.effective(plan), log: log)
                    }
                    row.add(result)
                    counts.add(result)
                }
                func top(_ week: Int) -> Top? { tops[week].map { Top(week: week, weight: $0) } }
                return Row(exercise: exercise, counts: row, first: tops.keys.min().flatMap(top),
                           last: tops.keys.max().flatMap(top))
            }
            return Day(day: day, rows: rows)
        }
        total = counts
    }
}
