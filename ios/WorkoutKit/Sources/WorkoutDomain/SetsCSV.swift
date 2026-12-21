import Foundation

/// "Export every set (CSV)": src/domain/stats.ts setsCsv over the Progress
/// screen's input (src/db/stats.ts loadStatsInput). One row per logged set,
/// skips included, oldest first, weights in the unit they were logged in.
public enum SetsCSV {
    public static let header = [
        "date", "time", "program", "week", "day", "exercise", "weight", "unit", "reps", "seconds", "rounds",
        "skipped", "note", "type",
    ]

    static let typeLabels = ["warmup": "warm-up", "drop": "drop", "failure": "failure", "amrap": "amrap"]

    /// The web's file name, from the UTC date of the export.
    public static func fileName(at ms: Int64) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return "workout-sets-\(formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))).csv"
    }

    /// csvCell: text that a spreadsheet would run as a formula gets a leading
    /// apostrophe, and anything with quotes, commas, line breaks or outer
    /// whitespace is quoted.
    public static func cell(_ value: RecordValue?) -> String {
        var s: String
        var isText = false
        switch value {
        case nil, .null?: return ""
        case .stringUnits(let key)?:
            // A lone surrogate becomes U+FFFD, as it does when the browser writes the file.
            s = String(decoding: key.units, as: UTF16.self)
            isText = true
        case .integer(let i)?: s = JSNumber.string(Double(i))
        case .fraction(let n)?: s = JSNumber.string(n)
        case .bool(let b)?: s = b ? "true" : "false"
        case .array?, .object?: return ""
        }
        if isText, let first = s.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) {
            s = "'" + s
        }
        let needsQuotes = s.unicodeScalars.contains { "\",\n\r".unicodeScalars.contains($0) }
            || JSNumber.webTrimmed(s) != s
        return needsQuotes ? "\"" + s.replacing("\"", with: "\"\"") + "\"" : s
    }

    /// Every record of the four kinds, deleted ones included, as the web reads them.
    public static func make(programs: [RecordValue], days: [RecordValue], exercises: [RecordValue],
                            logs: [RecordValue], calendar: Calendar) -> String {
        func live(_ r: RecordValue) -> Bool { !r.has("deletedAt") }
        let liveProgramIDs = Set(programs.filter(live).map(\.id))
        // liveTraining, then latestPerPlan over the logs in key order.
        let training = logs.filter { live($0) && liveProgramIDs.contains($0["programId"].key ?? "") }
            .sorted { $0.id < $1.id }
        var best = [RecordKey: RecordValue]()
        for l in training {
            let plan = l["setPlanId"].key ?? ""
            let updated = l["updatedAt"].number ?? 0
            if let b = best[plan] {
                let bUpdated = b["updatedAt"].number ?? 0
                guard updated > bUpdated || (updated == bUpdated && l.id > b.id) else { continue }
            }
            best[plan] = l
        }
        let latest = training.filter { best[$0["setPlanId"].key ?? ""] == $0 }

        let shownPrograms = Dictionary(
            programs.filter { live($0) && $0["isTemplate"] != .bool(true) }.map { ($0.id, $0) },
            uniquingKeysWith: { _, last in last })
        let liveDays = Dictionary(days.filter(live).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let byID = Dictionary(exercises.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })

        let rows = latest
            .filter { l in
                shownPrograms[l["programId"].key ?? ""] != nil && byID[l["exerciseId"].key ?? ""]?["name"].key != nil
            }
            .enumerated()
            .sorted { a, b in
                let x = a.element["date"].number ?? 0, y = b.element["date"].number ?? 0
                return x != y ? x < y : a.offset < b.offset
            }
            .map { pair -> [String] in
                let l = pair.element
                let ex = byID[l["exerciseId"].key ?? ""] ?? .null
                let done = l["done"] == .bool(true)
                let (date, time) = stamp(l["date"].number ?? .nan, calendar)
                func ifDone(_ key: String) -> RecordValue? { done ? l[key] : nil }
                let weight = ifDone("actualWeight")
                let unit: RecordValue? = done && l.has("actualWeight") ? ex["progression"]["unit"] : nil
                let type: RecordValue? = done ? l["type"].text.flatMap { typeLabels[$0] }.map(RecordValue.string) : nil
                let skipped: RecordValue? = done ? nil : .string("yes")
                let cells: [RecordValue?] = [
                    .string(date), .string(time), shownPrograms[l["programId"].key ?? ""]?["name"], l["week"],
                    liveDays[ex["dayId"].key ?? ""]?["name"], ex["name"], weight, unit, ifDone("actualReps"),
                    ifDone("actualTime"), ifDone("actualRounds"), skipped, l["note"], type,
                ]
                return cells.map(cell)
            }
        let header = Self.header.map { cell(.string($0)) }
        return ([header] + rows).map { $0.joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// `new Date(t)` read back in local time: "2026-03-08" and "01:59".
    static func stamp(_ ms: Double, _ calendar: Calendar) -> (String, String) {
        // ±8.64e15 ms is the Date range; outside it the web prints NaN.
        guard ms.isFinite, ms.magnitude <= 8.64e15 else { return ("NaN-NaN-NaN", "NaN:NaN") }
        let date = Date(timeIntervalSince1970: ms.rounded(.towardZero) / 1000)
        let c = calendar.dateComponents([.era, .year, .month, .day, .hour, .minute], from: date)
        func pad(_ n: Int?) -> String {
            let s = String(n ?? 0)
            return s.count < 2 ? "0" + s : s
        }
        // Gregorian era 0 is BC: the web counts years astronomically (1 BC is year 0).
        let year = c.era == 0 ? 1 - (c.year ?? 0) : (c.year ?? 0)
        return ("\(year)-\(pad(c.month))-\(pad(c.day))", "\(pad(c.hour)):\(pad(c.minute))")
    }
}
