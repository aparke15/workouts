public enum Goals {
    public static func effective(_ plan: RecordValue) -> RecordValue {
        var goal = RecordValue.Fields()
        for (key, field) in [("weight", "goalWeight"), ("reps", "goalReps"), ("time", "goalTime")] {
            let override = plan["override"][key]
            goal[key] = override == .null ? plan.fields?[field] : override
        }
        return .object(goal)
    }

    public static func overridden(_ plan: RecordValue) -> Bool {
        ["weight", "reps", "time"].contains { plan["override"].has($0) }
    }

    public static func result(metric: String, goal: RecordValue, log: RecordValue) -> String {
        guard log["done"] == true else { return "skipped" }
        var pairs = [(Double, Double)]()
        if metric == "weight_reps", goal.has("weight") {
            pairs.append((log["actualWeight"].number ?? 0, goal["weight"].number ?? 0))
        }
        if metric == "weight_reps" || metric == "reps_only" {
            pairs.append((log["actualReps"].number ?? 0, goal["reps"].number ?? 0))
        }
        if metric == "time" { pairs.append((log["actualTime"].number ?? 0, goal["time"].number ?? 0)) }
        if pairs.contains(where: { $0.0 < $0.1 }) { return "below" }
        return pairs.contains(where: { $0.0 > $0.1 }) ? "above" : "at"
    }
    public static func status(metric: String, goal: RecordValue, log: RecordValue?) -> String {
        guard let log else { return "open" }
        if log["done"] != true { return "skip" }
        if !SetRules.judged(log["type"].text) { return "logged" }
        return result(metric: metric, goal: goal, log: log) == "below" ? "miss" : "hit"
    }

    public static func earnedBump(_ ex: RecordValue, plans: [RecordValue], logs: [RecordValue], range: RepRange) -> Bool
    {
        let byPlan = Dictionary(logs.map { ($0["setPlanId"], $0) }, uniquingKeysWith: { _, last in last })
        let judged = plans.filter {
            SetRules.judged(SetRules.typeOf(ex, plan: $0, plans: plans, log: byPlan[$0["id"]]))
        }
        return !judged.isEmpty
            && judged.allSatisfy { plan in
                guard let log = byPlan[plan["id"]] else { return false }
                return log["done"] == true && (log["actualReps"].number ?? 0) >= range.maximum
            }
    }

    public struct Changes: Sendable {
        public fileprivate(set) var create = [RecordValue]()
        public fileprivate(set) var update = [(id: RecordKey, goals: RecordValue)]()
        public fileprivate(set) var remove = [RecordKey]()
    }

    private struct Chain {
        // Only undefined stops propagation. JavaScript coerces an explicit
        // null to zero when adding the increment, even when it is zero.
        var weight: RecordValue?
        var reps, time: Double?
        func next(_ plan: RecordValue) -> Chain {
            let o = plan["override"]["propagate"] == true ? plan["override"] : .null
            return Chain(
                weight: o["weight"] == .null ? plan.fields?["goalWeight"] : o["weight"],
                reps: o["reps"].number ?? reps, time: o["time"].number ?? time)
        }
        func goals(_ metric: String, _ range: RepRange?) -> RecordValue.Fields {
            var fields = RecordValue.Fields()
            if metric == "weight_reps" { fields["goalWeight"] = weight }
            if metric == "weight_reps" || metric == "reps_only" {
                fields["goalReps"] = (reps ?? range?.maximum).map(RecordValue.numeric)
            }
            if metric == "time" { fields["goalTime"] = (time ?? range?.maximum).map(RecordValue.numeric) }
            return fields
        }
    }

    /// Diff a single exercise's live plans. Logged weeks retain their goals,
    /// even when a set is added or removed during the workout.
    public static func generate(
        exercise ex: RecordValue, weeks: Int, plans: [RecordValue], logs: [RecordValue],
        frozen: Set<Int>, current: Int
    ) -> Changes {
        let logged = Set(logs.map { $0["setPlanId"] })
        let range = RepRange(ex["repRange"].text ?? "")
        let metric = ex["metric"].text ?? ""
        let from = ex["activeFromWeek"].int ?? 1
        let until = min(weeks, ex["activeUntilWeek"].int ?? weeks)
        var changes = Changes()
        var byWeek = [Int: [Int: RecordValue]]()
        var order = [Int: [Int]]()
        var weekOrder = [Int]()
        for p in plans {
            guard let w = p["week"].int, let n = p["setNumber"].int else { continue }
            if byWeek[w] == nil { weekOrder.append(w) }
            if byWeek[w]?[n] == nil {
                order[w, default: []].append(n)
            } else if !frozen.contains(w) {
                changes.remove.append(p.id)
                continue
            }
            byWeek[w, default: [:]][n] = p
        }
        for w in weekOrder where (w < from || w > until) && !frozen.contains(w) {
            changes.remove += (order[w] ?? []).compactMap { byWeek[w]?[$0]?.id }
        }
        guard from <= until else { return changes }
        let initial = Chain(weight: ex.fields?["startWeight"])
        func inherited(_ chains: [Int: Chain], _ n: Int) -> Chain {
            let closest = chains.keys.filter { $0 <= n }.max() ?? chains.keys.min()
            return closest.flatMap { chains[$0] } ?? initial
        }
        var previous = [Int: Chain]()
        for week in from...until {
            let existing = byWeek[week] ?? [:]
            let numbers = order[week] ?? []
            let count = max(0, ex.setCount(week: week))
            var next = [Int: Chain]()
            func create(_ n: Int, _ chain: Chain) {
                var draft = chain.goals(metric, range)
                draft["week"] = .integer(Int64(week))
                draft["setNumber"] = .integer(Int64(n))
                changes.create.append(.object(draft))
            }
            if frozen.contains(week) {
                for n in numbers { next[n] = inherited(previous, n).next(existing[n]!) }
                if week >= current {
                    var kept = [Int]()
                    for n in numbers {
                        let p = existing[n]!
                        if n > count && !logged.contains(p["id"]) {
                            changes.remove.append(p.id)
                        } else {
                            kept.append(n)
                        }
                    }
                    var last = kept.max() ?? 0
                    for _ in 0..<max(0, count - kept.count) {
                        last += 1
                        create(last, inherited(next.isEmpty ? previous : next, last))
                    }
                }
            } else {
                var bump = 0.0
                let p = ex["progression"]
                if week > from && metric == "weight_reps" {
                    let prior = (order[week - 1] ?? []).compactMap { byWeek[week - 1]?[$0] }
                    if p["type"] == "fixed_increment"
                        || (p["type"] == "double_progression"
                            && range.map({
                                earnedBump(
                                    ex, plans: prior, logs: logs.filter { $0["week"].int == week - 1 }, range: $0)
                            }) == true)
                    {
                        bump = p["increment"].number ?? 0
                    }
                }
                for n in 1..<(count + 1) {
                    var chain = week == from ? initial : inherited(previous, n)
                    chain.weight = chain.weight.map { .numeric(SetRules.round(($0.number ?? 0) + bump)) }
                    if let plan = existing[n] {
                        var goals = chain.goals(metric, range)
                        if goals != plan.selecting(["goalWeight", "goalReps", "goalTime"]) {
                            changes.update.append((plan.id, .object(goals)))
                        }
                        goals["override"] = plan.fields?["override"]
                        next[n] = chain.next(.object(goals))
                    } else {
                        create(n, chain)
                        next[n] = chain
                    }
                }
                for n in numbers where n > count { changes.remove.append(existing[n]!.id) }
            }
            if !next.isEmpty { previous = next }
        }
        return changes
    }
}
