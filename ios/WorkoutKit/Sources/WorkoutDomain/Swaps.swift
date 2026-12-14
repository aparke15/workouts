import Foundation

public enum Swaps {
    public static func differentExercise(_ ex: RecordValue, name: String, startWeight: Double?) -> RecordValue {
        var fields = ex.fields ?? [:]
        fields["name"] = .string(name.trimmingCharacters(in: .whitespacesAndNewlines))
        fields["startWeight"] = ex["metric"] == "weight_reps" ? startWeight.map(RecordValue.numeric) : nil
        for key in ["perSide", "bar", "notes"] { fields[key] = nil }
        return .object(fields)
    }

    public static func today(_ planned: RecordValue, week: Int, open: Int, name: String, startWeight: Double?) throws
        -> RecordValue
    {
        if planned["metric"] == "interval" { throw DomainError("a timer can't be swapped for today") }
        if open <= 0 { throw DomainError("no sets left to swap") }
        var ex = planned.selecting(["programId", "dayId", "metric", "repRange", "restSeconds", "supersetId"])
        ex["order"] = .numeric(
            (planned["order"].number ?? 0) + (planned["swapOf"].key?.units.isEmpty == false ? 0.01 : 0.5))
        ex["defaultSets"] = .integer(Int64(open))
        let p = planned["progression"]
        ex["progression"] = ["type": "none", "increment": p["increment"], "unit": p["unit"]]
        ex["weekSetCounts"] = [:]
        ex["activeFromWeek"] = .integer(Int64(week))
        ex["activeUntilWeek"] = .integer(Int64(week))
        ex["swapOf"] = planned["swapOf"] == .null ? planned["id"] : planned["swapOf"]
        return differentExercise(.object(ex), name: name, startWeight: startWeight)
    }

    public static func replacements(_ exercises: [RecordValue], for planned: RecordKey) -> [Int: RecordValue] {
        var result = [Int: RecordValue]()
        for e in exercises.sorted(by: { $0.order < $1.order })
        where e["swapOf"] == .stringUnits(planned) && !e.has("deletedAt") {
            if let w = e["activeFromWeek"].int { result[w] = e }
        }
        return result
    }

    public static func giver(of replacement: RecordValue, in exercises: [RecordValue]) -> RecordValue? {
        guard let id = replacement["swapOf"].key, !id.units.isEmpty else { return nil }
        return exercises.filter { e in
            !e.has("deletedAt") && e.id != replacement.id && e.order < replacement.order
                && (e["id"] == .stringUnits(id)
                    || (e["swapOf"] == .stringUnits(id) && e["activeFromWeek"] == replacement["activeFromWeek"]))
        }.sorted { $0.order > $1.order }.first
    }

    public static func withWeekCount(_ exercise: RecordValue, week: Int, count: Int) -> RecordValue {
        var counts = exercise["weekSetCounts"].fields ?? [:]
        counts[String(week)] = count == exercise["defaultSets"].int ? nil : .integer(Int64(count))
        return .object(counts)
    }

    public static func countsGivenBack(to giver: RecordValue, from replacement: RecordValue) -> RecordValue {
        let w = replacement["activeFromWeek"].int ?? 1
        return withWeekCount(giver, week: w, count: giver.setCount(week: w) + replacement.setCount(week: w))
    }
}

extension RecordValue {
    var order: Double { self["order"].number ?? 0 }
    public func setCount(week: Int) -> Int { self["weekSetCounts"][String(week)].int ?? self["defaultSets"].int ?? 0 }
}
