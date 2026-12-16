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

    public static func startWeight(logs: [RecordValue], range: RepRange?, increment: Double) -> RecordValue {
        struct SetResult {
            let week: Int
            let weight, reps: Double
        }
        let usable = logs.compactMap { log -> SetResult? in
            guard log["done"] == true, SetRules.judged(log["type"].text), let week = log["week"].int,
                let weight = log["actualWeight"].number, weight > 0, let reps = log["actualReps"].number
            else { return nil }
            return SetResult(week: week, weight: weight, reps: reps)
        }
        guard let range, let week = usable.map(\.week).max() else {
            return ["kind": "none", "reason": "no weighted sets logged"]
        }
        let last = usable.filter { $0.week == week }
        let groups = Dictionary(grouping: last, by: \.weight)
        let (weight, sets) = groups.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }!
        func number(_ n: Double) -> String { Int(exactly: n).map(String.init) ?? String(n) }
        func format(_ n: Double) -> String {
            String(format: "%.2f", n).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        }
        let summary = "wk \(week): " + last.map { "\(format($0.weight))×\(number($0.reps))" }.joined(separator: ", ")
        func result(_ kind: String, _ value: Double, _ reason: String) -> RecordValue {
            ["kind": .string(kind), "weight": .numeric(value), "reason": .string(reason), "lastWeek": .string(summary)]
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
    /// Live source exercises, matched against the completed program including
    /// archived exercises. Preserve the input order of each exercise's logs.
    public static func forProgram(
        days: [RecordValue], source: [RecordValue], finished: [RecordValue], logs: [RecordValue],
        convertUnits: Bool = false
    ) -> [RecordValue] {
        func key(_ e: RecordValue) -> String { normalizeName(e["name"].text ?? "") }
        let byName = Dictionary(grouping: finished, by: key)
        let byID = Dictionary(finished.map { ($0["id"], $0) }, uniquingKeysWith: { first, _ in first })
        var byLift = [String: [RecordValue]]()
        for log in logs {
            guard let ex = byID[log["exerciseId"]] else { continue }
            byLift[key(ex), default: []].append(log)
        }
        let order = Dictionary(days.map { ($0["id"], $0.order) }, uniquingKeysWith: { _, last in last })
        let lasting = source.filter {
            $0["metric"] == "weight_reps" && !$0.has("replacedById") && !$0.has("activeUntilWeek")
        }
        let sorted = lasting.sorted { (order[$0["dayId"]] ?? 0, $0.order) < (order[$1["dayId"]] ?? 0, $1.order) }
        return sorted.map { exercise in
            let matches = byName[key(exercise)] ?? []
            let unit = exercise["progression"]["unit"]
            var converted = false
            let sets = (byLift[key(exercise)] ?? []).map { log -> RecordValue in
                guard convertUnits, let weight = log["actualWeight"].number,
                      let from = byID[log["exerciseId"]]?["progression"]["unit"], from != unit,
                      var fields = log.fields else { return log }
                // history.weightIn rounds to whole pounds or half kilos.
                let value = unit == "kg" ? (weight * 0.45359237 * 2).rounded() / 2 : (weight / 0.45359237).rounded()
                fields["actualWeight"] = .numeric(value)
                if log["done"] == true, SetRules.judged(log["type"].text), value > 0, log.has("actualReps") {
                    converted = true
                }
                return .object(fields)
            }
            let range = RepRange(exercise["repRange"].text ?? "")
            let rec = startWeight(logs: sets, range: range, increment: exercise["progression"]["increment"].number ?? 0)
            var item: RecordValue.Fields = ["exercise": exercise, "rec": rec]
            item["matched"] = matches.first
            if converted { item["converted"] = true }
            return .object(item)
        }
    }
}
