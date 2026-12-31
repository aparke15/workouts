import Foundation

func grouped(_ count: Int) -> String { count.formatted(.number.locale(Locale(identifier: "en_US"))) }

extension BackupRules {
    public static func sectionLabel(_ s: RecordValue) -> String {
        let name = s["name"].text ?? ""
        if s["id"] == .null { return name }
        if s["role"] == "client" { return "training with your trainer" }
        return s["personal"] == true ? "my programs" : "\(name) (client)"
    }

    public func rowCount(_ rows: RecordValue) -> Int {
        ordered(rows).reduce(0) { $0 + ($1.1.elements?.count ?? 0) }
    }

    public func summarize(_ file: RecordValue) -> [String] {
        func count(_ items: RecordValue, _ noun: String, matching: (RecordValue) -> Bool = { _ in true }) -> String {
            let n = (items.elements ?? []).filter { $0.live && matching($0) }.count
            return "\(grouped(n)) \(noun)" + (n == 1 ? "" : "s")
        }
        var lines = (file["spaces"].elements ?? []).map { s in
            let programs = count(s["records"]["programs"], "program") { $0.id != SlotID.oneOffs }
            let sets = count(s["records"]["setLogs"], "set") { $0["done"] == true }
            return "\(Self.sectionLabel(s)): \(programs), \(sets)"
        }
        let a = file["account"]
        lines.append(count(a["bodyEntries"], "weigh-in") + ", " + count(a["timers"], "timer"))
        return lines
    }

    public static func describeCounts(_ counts: RecordValue) -> String {
        let parts = [
            ("added", "adds %@"), ("updated", "updates %@"), ("keptNewer", "%@ already newer here"),
            ("deleted", "deletes %@"), ("same", "%@ the same"), ("trainers", "%@ your trainer’s to change"),
        ]
        return describe(counts, parts) ?? "nothing in it"
    }

    public static func describeSkipped(_ counts: RecordValue) -> String? {
        let parts = [
            ("unknownKind", "%@ this version can’t read yet: update the app and restore again"),
            ("invalid", "%@ damaged"), ("tooLarge", "%@ too large to sync"), ("future", "%@ dated in the future"),
        ]
        return describe(counts, parts).map { "left out: " + $0 }
    }

    private static func describe(_ counts: RecordValue, _ parts: [(String, String)]) -> String? {
        let text = parts.compactMap { key, format -> String? in
            guard let n = counts[key].int, n != 0 else { return nil }
            return String(format: format, grouped(n))
        }
        return text.isEmpty ? nil : text.joined(separator: " · ")
    }

    public static func shouldNudge(_ facts: RecordValue) -> Bool {
        guard let first = facts["firstDataAt"].number, facts["workoutInProgress"] != true,
            let now = facts["now"].number, now >= (facts["snoozedUntil"].number ?? -.infinity)
        else { return false }
        let sync = facts["syncOn"] == true ? facts["lastSyncedAt"].number ?? 0 : 0
        return now - max(first, sync, facts["lastExportAt"].number ?? 0) >= 30 * 86_400_000
    }
}

extension LocalDates {
    public func backupFileName(at: Int64) -> String { "workout-guy-backup-\(dateKey(at)).json" }

    /// "today 2:14 pm", "yesterday 9:03 am" or "dec 3", as on web.
    public func whenSynced(_ at: Int64, _ now: Int64) -> String {
        let days = daysBetween(at, now)
        let c = parts(at)
        if days == 0 || days == 1 {
            let hour = c.hour!
            let time = String(format: "%d:%02d", (hour + 11) % 12 + 1, c.minute!)
            return (days == 0 ? "today " : "yesterday ") + time + (hour < 12 ? " am" : " pm")
        }
        let month = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"][c.month! - 1]
        return "\(month) \(c.day!)" + (c.year == parts(now).year ? "" : ", \(c.year!)")
    }

    public func storageLine(_ facts: RecordValue) -> RecordValue {
        let now = Int64(facts["now"].int ?? 0)
        var out = [RecordValue]()
        func add(_ text: String) { out.append(["text": .string(text)]) }
        if facts["syncOn"] == true {
            if let t = facts["lastSyncedAt"].int, t != 0 { add("last synced " + whenSynced(Int64(t), now)) }
            let loading = facts["loading"] == true
            if loading { add("still loading this space") }
            let waiting = facts["waiting"].int ?? 0
            if waiting > 0 || !loading { add(waiting > 0 ? "\(waiting) waiting" : "nothing waiting") }
            if let n = facts["refused"].int, n > 0 {
                out.append(["text": .string("\(n) couldn't sync"), "bad": true, "refused": true])
            }
        } else {
            add("kept on this phone only")
        }
        if let t = facts["lastExportAt"].int, t != 0 {
            let days = max(0, daysBetween(Int64(t), now))
            add("backed up " + (days == 0 ? "today" : days == 1 ? "yesterday" : "\(days) days ago"))
        } else {
            add("backed up never")
        }
        return .array(out)
    }
}
