import Foundation

extension LocalDates {
    /// Like calendar.ts, keep insertion order for days. Finished workouts
    /// precede loose sets, including when a loose set has an earlier date.
    public func trainingByDay(
        programs: [RecordValue], days: [RecordValue], exercises: [RecordValue],
        workouts: [RecordValue], logs: [RecordValue]
    ) -> [(String, [RecordValue])] {
        let live = Set(programs.filter { !$0.has("deletedAt") }.map { $0["id"] })
        func counts(_ row: RecordValue) -> Bool {
            !row.has("deletedAt") && live.contains(row["programId"])
        }
        func lookup(_ list: [RecordValue], _ key: String) -> RecordValue.Fields {
            Dictionary(list.map { ($0.id, $0[key]) }, uniquingKeysWith: { _, last in last })
        }
        let dayNames = lookup(days, "name")
        let programNames = lookup(programs, "name")
        let dayOf = lookup(exercises, "dayId")
        var order = [String]()
        var result = [String: [RecordValue]]()
        // Date applies TimeClip only at conversion. Group ordering and the
        // earliest log in each group still use the original number.
        func dateKeyForTraining(_ milliseconds: Double) -> String {
            guard abs(milliseconds) <= 8_640_000_000_000_000 else { return "NaN-NaN-NaN" }
            return dayKey(Int64(milliseconds))
        }
        func add(_ key: String, _ fields: RecordValue.Fields) {
            if result[key] == nil { order.append(key) }
            var row = fields
            let pid = row["programId"]?.key ?? ""
            row["programName"] = programNames[pid] ?? ""
            row["dayName"] = dayNames[row["dayId"]?.key ?? ""] ?? "workout"
            if pid == SlotID.oneOffs { row["oneOff"] = true }
            result[key, default: []].append(.object(row))
        }
        func slot(_ row: RecordValue, _ day: RecordKey) -> RecordKey {
            (row["programId"].key ?? "") + "|" + day + RecordKey("|\(row["week"].int ?? 0)")
        }
        // A finished slot covers all its own logs, even if the other copy
        // won. A loose set on the other side only overlaps on that local day.
        struct FinishedDay: Hashable {
            let date: String
            let program, day: RecordKey
            let week: Int
            let copied: Bool
        }
        func finishedDay(_ row: RecordValue, _ day: RecordKey, _ date: String, copied: Bool) -> FinishedDay {
            FinishedDay(date: date, program: DeviceCopy(row["programId"].key ?? "").origin,
                        day: DeviceCopy(day).origin, week: row["week"].int ?? 0, copied: copied)
        }
        let visible = workouts.filter(counts)
        let covered = Set(visible.map { slot($0, $0["dayId"].key ?? "") })
        var finishedDays = Set<FinishedDay>()
        let finished = DeviceCopy.countedOnce(visible).sorted { ($0["endedAt"].number ?? 0) < ($1["endedAt"].number ?? 0) }
        for w in finished {
            guard let end = w["endedAt"].number, let day = w["dayId"].key else { continue }
            let key = dateKeyForTraining(end)
            finishedDays.insert(finishedDay(w, day, key, copied: DeviceCopy(w.id).depth > 0))
            var d = w.selecting(["id", "programId", "dayId", "week", "activeMs"])
            d["workoutId"] = w["id"]
            add(key, d)
        }

        struct Loose {
            let key: String
            var row: RecordValue.Fields
            var at: Double
            var plans: Set<RecordKey>
        }
        var loose = [RecordKey: Loose]()
        var keys = [RecordKey]()
        for log in DeviceCopy.countedOnce(logs.filter(counts)) where log["done"] == true && log["type"] != "warmup" {
            guard let day = dayOf[log["exerciseId"].key ?? ""]?.key, !day.units.isEmpty,
                !covered.contains(slot(log, day)), let at = log["date"].number, let plan = log["setPlanId"].key
            else { continue }
            let key = dateKeyForTraining(at)
            if finishedDays.contains(finishedDay(log, day, key, copied: DeviceCopy(log.id).depth == 0)) { continue }
            let id = RecordKey(key) + "|" + slot(log, day)
            if let old = loose[id]?.at {
                loose[id]?.at = min(old, at)
                loose[id]?.plans.insert(plan)
            } else {
                keys.append(id)
                let row: RecordValue.Fields = [
                    "id": .stringUnits(id), "programId": log["programId"], "dayId": .stringUnits(day),
                    "week": log["week"],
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
