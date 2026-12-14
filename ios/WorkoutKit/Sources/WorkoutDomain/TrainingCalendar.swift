import Foundation

extension LocalDates {
    /// Like calendar.ts, keep insertion order for days. Finished workouts
    /// precede loose sets, including when a loose set has an earlier date.
    public func trainingByDay(
        programs: [RecordValue], days: [RecordValue], exercises: [RecordValue],
        workouts: [RecordValue], logs: [RecordValue]
    ) -> [(String, [RecordValue])] {
        let live = Set(programs.filter { !$0.has("deletedAt") }.map(\.id))
        func counts(_ row: RecordValue) -> Bool {
            !row.has("deletedAt") && live.contains(row["programId"].text ?? "")
        }
        func lookup(_ list: [RecordValue], _ key: String) -> [String: RecordValue] {
            Dictionary(list.map { ($0.id, $0[key]) }, uniquingKeysWith: { _, last in last })
        }
        let dayNames = lookup(days, "name")
        let programNames = lookup(programs, "name")
        let dayOf = lookup(exercises, "dayId")
        var order = [String]()
        var result = [String: [RecordValue]]()
        var covered = Set<String>()
        func add(_ key: String, _ fields: [String: RecordValue]) {
            if result[key] == nil { order.append(key) }
            var row = fields
            let pid = row["programId"]?.text ?? ""
            row["programName"] = programNames[pid] ?? ""
            row["dayName"] = dayNames[row["dayId"]?.text ?? ""] ?? "workout"
            if pid == SlotID.oneOffs { row["oneOff"] = true }
            result[key, default: []].append(.object(row))
        }
        func slot(_ row: RecordValue, _ day: String) -> String {
            "\(row["programId"].text ?? "")|\(day)|\(row["week"].int ?? 0)"
        }
        let finished = workouts.filter(counts).sorted { ($0["endedAt"].number ?? 0) < ($1["endedAt"].number ?? 0) }
        for w in finished {
            guard let end = w["endedAt"].int, let day = w["dayId"].text else { continue }
            covered.insert(slot(w, day))
            var d = w.selecting(["id", "programId", "dayId", "week", "activeMs"])
            d["workoutId"] = w["id"]
            add(dayKey(Int64(end)), d)
        }

        struct Loose {
            let key: String
            var row: [String: RecordValue]
            var at: Int
            var plans: Set<String>
        }
        var loose = [String: Loose]()
        var keys = [String]()
        for log in logs where counts(log) && log["done"] == true && log["type"] != "warmup" {
            guard let day = dayOf[log["exerciseId"].text ?? ""]?.text, !day.isEmpty,
                !covered.contains(slot(log, day)), let at = log["date"].int, let plan = log["setPlanId"].text
            else { continue }
            let key = dayKey(Int64(at))
            let id = "\(key)|\(slot(log,day))"
            if let old = loose[id]?.at {
                loose[id]?.at = min(old, at)
                loose[id]?.plans.insert(plan)
            } else {
                keys.append(id)
                let row: [String: RecordValue] = [
                    "id": .string(id), "programId": log["programId"], "dayId": .string(day), "week": log["week"],
                ]
                loose[id] = Loose(key: key, row: row, at: at, plans: [plan])
            }
        }
        for var x in keys.compactMap({ loose[$0] }).sorted(by: { $0.at < $1.at }) {
            x.row["sets"] = .integer(Int64(x.plans.count))
            add(x.key, x.row)
        }
        return order.map { ($0, result[$0] ?? []) }
    }
}
