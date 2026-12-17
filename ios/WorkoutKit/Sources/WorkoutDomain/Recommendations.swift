import Foundation

public struct RepRange: Sendable, Equatable {
    public let minimum, maximum: Double
    public let seconds: Bool
    public init?(_ text: String) {
        let parts = text.lowercased().components(separatedBy: CharacterSet(charactersIn: "-–"))
        guard (1...2).contains(parts.count) else { return nil }
        var parsed = [(Double, Character?)]()
        for part in parts {
            guard
                let m = part.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(
                    of: /([0-9]+(?:\.[0-9]+)?)\s*(s|sec|m|min)?/),
                let n = Double(m.1)
            else { return nil }
            parsed.append((n, m.2?.first))
        }
        let unit = parsed.last?.1 ?? parsed[0].1
        minimum = parsed[0].0 * ((parsed[0].1 ?? unit) == "m" ? 60 : 1)
        maximum = parsed[parsed.count - 1].0 * (unit == "m" ? 60 : 1)
        seconds = unit != nil
        if minimum <= 0 || maximum < minimum { return nil }
    }
}

public enum Recommendations {
    public static func normalizeName(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "[^a-z0-9]", with: "", options: .regularExpression)
    }

    private struct SetResult {
        let week: Int
        let reps: Double
        var weight: Double
        var converted = false

        init?(_ log: RecordValue) {
            guard log["done"] == true, SetRules.judged(log["type"].text), let week = log["week"].int,
                  let weight = log["actualWeight"].number, weight > 0, let reps = log["actualReps"].number
            else { return nil }
            self.week = week
            self.weight = weight
            self.reps = reps
        }

        mutating func convert(to unit: RecordValue) {
            // Web history.weightIn rounds to whole pounds or half kilos.
            weight = unit == "kg" ? (weight * 0.45359237 * 2).rounded() / 2 : (weight / 0.45359237).rounded()
            converted = true
        }
    }

    public static func startWeight(logs: [RecordValue], range: RepRange?, increment: Double) -> RecordValue {
        recommendation(logs.compactMap(SetResult.init), range: range, increment: increment).rec
    }

    private static func recommendation(_ usable: [SetResult], range: RepRange?, increment: Double)
        -> (rec: RecordValue, converted: Bool) {
        guard let range, let week = usable.map(\.week).max() else {
            return (["kind": "none", "reason": "no weighted sets logged"], false)
        }
        let last = usable.filter { $0.week == week }
        let converted = last.contains(where: \.converted)
        let groups = Dictionary(grouping: last, by: \.weight)
        let (weight, sets) = groups.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }!
        func number(_ n: Double) -> String { Int(exactly: n).map(String.init) ?? String(n) }
        func format(_ n: Double) -> String {
            String(format: "%.2f", n).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        }
        let summary = "wk \(week): " + last.map { "\(format($0.weight))×\(number($0.reps))" }.joined(separator: ", ")
        func result(_ kind: String, _ value: Double, _ reason: String) -> (RecordValue, Bool) {
            (["kind": .string(kind), "weight": .numeric(value), "reason": .string(reason), "lastWeek": .string(summary)], converted)
        }
        let w = format(weight)
        let top = number(range.maximum)
        if sets.allSatisfy({ $0.reps >= range.maximum }) {
            return result(
                "bump", SetRules.round(weight + increment),
                "hit \(top) on every set at \(w), so add \(format(increment))")
        }
        if sets.filter({ $0.reps >= range.minimum }).count * 2 >= sets.count {
            return result("repeat", weight, "in range at \(w) but not \(top) on every set, so repeat")
        }
        return result(
            "back_off", max(0, SetRules.round(weight - increment)),
            "mostly under \(number(range.minimum)) reps at \(w), so step back")
    }
}

extension Recommendations {
    /// Raw repository behavior is retained for web transcript replay.
    public enum HistoryMode: Sendable { case raw, nextDraft }

    /// Live source exercises, matched against the completed program including
    /// archived exercises. Preserve the input order of each exercise's logs.
    public static func forProgram(
        days: [RecordValue], source: [RecordValue], finished: [RecordValue], logs: [RecordValue],
        history: HistoryMode = .raw
    ) -> [RecordValue] {
        func key(_ e: RecordValue) -> String { normalizeName(e["name"].text ?? "") }
        let byName = Dictionary(grouping: finished, by: key)
        let byID = Dictionary(finished.map { ($0["id"], $0) }, uniquingKeysWith: { first, _ in first })
        let sides = history == .nextDraft ? byID.mapValues { Equipment.perSide(of: $0) } : [:]
        var byLift = [String: [(exercise: RecordValue, set: SetResult)]]()
        for log in logs {
            guard let ex = byID[log["exerciseId"]], let set = SetResult(log) else { continue }
            byLift[key(ex), default: []].append((ex, set))
        }
        let order = Dictionary(days.map { ($0["id"], $0.order) }, uniquingKeysWith: { _, last in last })
        let lasting = source.filter {
            $0["metric"] == "weight_reps" && !$0.has("replacedById") && !$0.has("activeUntilWeek")
        }
        let sorted = lasting.sorted { (order[$0["dayId"]] ?? 0, $0.order) < (order[$1["dayId"]] ?? 0, $1.order) }
        return sorted.map { exercise in
            let matches = byName[key(exercise)] ?? []
            let unit = exercise["progression"]["unit"]
            let target = history == .nextDraft ? Equipment.perSide(of: exercise) : [:]
            func differs(_ ex: RecordValue, _ field: String) -> Bool {
                (sides[ex["id"]]?[field] == true) != (target[field] == true)
            }

            // Never scale a total into a per-side load or compare a rep
            // target against a different way of counting. Filter first so
            // an older compatible week can still supply the recommendation.
            var weightMismatch = false, repsMismatch = false
            var sets = [SetResult]()
            for (ex, logged) in byLift[key(exercise)] ?? [] {
                let weight = differs(ex, "weight"), reps = differs(ex, "amount")
                if weight || reps {
                    weightMismatch = weightMismatch || weight
                    repsMismatch = repsMismatch || reps
                    continue
                }
                var set = logged
                if history == .nextDraft, ex["progression"]["unit"] != unit { set.convert(to: unit) }
                if set.weight > 0 { sets.append(set) }
            }
            let range = RepRange(exercise["repRange"].text ?? "")
            let (rec, converted) = recommendation(sets, range: range, increment: exercise["progression"]["increment"].number ?? 0)
            var item: RecordValue.Fields = ["exercise": exercise, "rec": rec]
            item["matched"] = matches.first { !differs($0, "weight") && !differs($0, "amount") }
            if weightMismatch || repsMismatch {
                item["excluded"] = weightMismatch ? (repsMismatch ? "both" : "weight") : "amount"
            }
            if converted { item["converted"] = true }
            return .object(item)
        }
    }
}
