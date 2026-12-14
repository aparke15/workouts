public enum Supersets {
    private static func linked(_ left: RecordValue, _ right: RecordValue) -> Bool {
        guard let id = left.fields?["supersetId"] else { return false }
        // Separately decoded JS objects and arrays never share reference identity.
        switch id {
        case .object, .array: return false
        default: return right.fields?["supersetId"] == id
        }
    }

    public static func groups(_ day: [RecordValue]) -> [[RecordValue]] {
        var groups = [[RecordValue]]()
        for ex in day {
            if let previous = groups.last?.last, linked(previous, ex) {
                groups[groups.count - 1].append(ex)
            } else {
                groups.append([ex])
            }
        }
        return groups
    }

    public static func labels(_ day: [RecordValue]) -> [RecordKey: String] {
        var labels = [RecordKey: String]()
        for (i, group) in groups(day).enumerated() where group.count > 1 {
            for (j, e) in group.enumerated() { labels[e.id] = "\(UnicodeScalar(65+i%26)!)\(j+1)" }
        }
        return labels
    }

    public static func linkToNext(_ day: [RecordValue], at index: Int, link: Bool, ids: some IDSource) -> [(
        RecordKey, RecordKey?
    )] {
        var changes = [(RecordKey, RecordKey?)]()
        var used = Set<RecordValue>()
        var start = 0
        for i in day.indices {
            if i + 1 < day.count
                && (i == index ? link : linked(day[i], day[i + 1]))
            {
                continue
            }
            let run = day[start...i]
            var id: RecordValue?
            if run.count > 1 {
                let existing = run.compactMap { $0.fields?["supersetId"] }.first { !used.contains($0) }
                let chosen = existing?.key.map(RecordValue.stringUnits) ?? .string(ids.nextID())
                used.insert(chosen)
                id = chosen
            }
            for ex in run where ex.fields?["supersetId"] != id { changes.append((ex.id, id?.key)) }
            start = i + 1
        }
        return changes
    }

    public static func afterSet(
        day: [RecordValue], plans: [RecordValue], logged: Set<RecordKey>, plan: RecordValue, done: Bool
    ) -> RecordValue {
        if logged.contains(plan.id) { return ["rest": "keep", "cheer": false] }
        let open = plans.filter { !logged.contains($0.id) && $0.id != plan.id }
        func left(_ e: RecordValue) -> Bool { open.contains { $0["exerciseId"] == e["id"] } }
        let group = groups(day).first { $0.contains { $0["id"] == plan["exerciseId"] } } ?? []
        func result(rest: Bool, next: RecordValue? = nil) -> RecordValue {
            var out: RecordValue.Fields = ["cheer": .bool(done), "rest": "stop"]
            if rest, let seconds = group.compactMap({ $0["restSeconds"].int }).max(), seconds > 0 {
                out["rest"] = [
                    "seconds": .integer(Int64(seconds)),
                    "label": .string(group.compactMap { $0["name"].text }.joined(separator: " + ")),
                ]
            }
            if let next, next["id"] != plan["exerciseId"] { out["next"] = next["id"] }
            return .object(out)
        }
        if group.count > 1, let index = group.firstIndex(where: { $0["id"] == plan["exerciseId"] }) {
            if let next = group.dropFirst(index + 1).first(where: left) { return result(rest: false, next: next) }
            if let next = group.first(where: left) { return result(rest: true, next: next) }
        }
        let mine = open.filter { $0["exerciseId"] == plan["exerciseId"] }
        if let ex = group.first, let next = mine.min(by: { ($0["setNumber"].int ?? 0) < ($1["setNumber"].int ?? 0) }),
            SetRules.plannedType(ex, plan: next, plans: plans) == "drop"
        {
            return result(rest: false)
        }
        return result(rest: day.contains(where: left))
    }
}
