import Foundation

/// Sunday weeks in the history reader's local calendar, independent of program weeks.
public struct MuscleHistory: Sendable {
    public struct Row: Sendable {
        public fileprivate(set) var sets = 0.0
        public fileprivate(set) var exercises = [String]()
        public var band: Int { sets == 0 ? 0 : sets < 4 ? 1 : sets < 10 ? 2 : 3 }
        public var setsText: String { "\(Int(sets))\(sets == sets.rounded() ? "" : ".5") \(sets == 1 ? "set" : "sets")" }
    }

    public struct Week: Sendable {
        public fileprivate(set) var sets = 0
        public fileprivate(set) var stretches = 0
        public fileprivate(set) var unknown = 0
        public fileprivate(set) var unknownNames = [String]()
        fileprivate var names = Set<RecordKey>()
        public var exercises: Int { names.count }
        fileprivate var rows = [String: Row]()
        public subscript(_ muscle: String) -> Row { rows[muscle] ?? Row() }
        public var ranked: [String] {
            rows.keys.sorted { a, b in self[a].sets == self[b].sets ? a < b : self[a].sets > self[b].sets }
        }

        public func headline(when: String) -> String {
            let order = ranked
            if let top = order.first {
                let ties = order.prefix { self[$0].sets == self[top].sets }
                let more = ties.count > 2 ? " +\(ties.count - 2)" : ""
                return "Most: \(ties.prefix(2).joined(separator: ", "))\(more) · \(self[top].setsText)"
            }
            if sets == 0 { return "No sets \(when) yet" }
            if unknown > 0 { return "The library doesn’t know these exercises yet" }
            let activity = stretches == 0 ? "cardio" : stretches == sets ? "stretches" : "cardio and stretches"
            return "Only \(activity) \(when). No muscle credit."
        }
    }

    public static let weekCount = 12
    private var weeks = [Date: Week]()
    private var last = [String: Date]()
    private let calendar: Calendar

    public func start(at now: Date, back: Int = 0) -> Date {
        calendar.progressWeek(at: now, back: max(0, min(back, Self.weekCount - 1)))
    }

    public subscript(_ start: Date) -> Week { weeks[start] ?? Week() }

    public func lastTrained(_ muscle: String, now: Date) -> String {
        guard let date = last[muscle] else { return "not yet" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        return days <= 0 ? "today" : days == 1 ? "yesterday" : "\(days) days ago"
    }

    private struct Classification {
        let name: String
        let key: RecordKey
        let stretch: Bool
        let unknown: Bool
        let credits: [(String, Double)]

        init?(_ exercise: RecordValue, _ library: ExerciseLibrary) {
            guard let raw = exercise["name"].text else { return nil }
            name = raw.unicodeScalars.split { isWebWhitespace($0.value) }.map(String.init).joined(separator: " ")
            key = RepsHistory.key(name, metric: exercise["metric"].text ?? "")
            let entry = library.find(name)
            stretch = entry?.stretch == true
            unknown = entry?.muscles.isEmpty ?? true
            let main = ExerciseLibrary.groups(entry?.mainMuscles ?? [])
            // A jump or throw is half a set for every muscle it works.
            let jump = entry?.plyometric != nil
            credits = ExerciseLibrary.groups(entry?.muscles ?? []).filter { $0 != "cardio" }.map {
                ($0, main.contains($0) && !jump ? 1 : 0.5)
            }
        }
    }

    /// Input is in primary-key order. Resolve winners before filtering by date,
    /// set type or exercise. An archived exercise can still name a live set.
    package init(dates: LocalDates, exercises: [RecordValue], completed: [RecordValue],
                 library: ExerciseLibrary = .builtIn) {
        var local = dates.calendar
        local.firstWeekday = 1
        calendar = local
        let byID = Dictionary(uniqueKeysWithValues: exercises.map { ($0.id, $0) })
        // Classify each used exercise once. Two exercise IDs can share a name.
        var cache = [RecordKey: Classification]()
        var seen = [Date: Set<RecordKey>]()
        for log in completed where log["type"] != "warmup" {
            guard let id = log["exerciseId"].key, let ms = log["date"].number, abs(ms) <= 8.64e15 else { continue }
            if cache[id] == nil, let ex = byID[id] { cache[id] = Classification(ex, library) }
            guard let info = cache[id] else { continue }
            let date = Date(timeIntervalSince1970: ms.rounded(.towardZero) / 1000)
            let key = start(at: date)
            let first = seen[key, default: []].insert(RecordKey(info.name)).inserted
            weeks[key, default: Week()].sets += 1
            weeks[key]?.names.insert(info.key)
            if info.stretch {
                weeks[key]?.stretches += 1
            } else if info.unknown {
                weeks[key]?.unknown += 1
                if first { weeks[key]?.unknownNames.append(info.name) }
            } else {
                for (muscle, credit) in info.credits {
                    weeks[key]?.rows[muscle, default: Row()].sets += credit
                    if first { weeks[key]?.rows[muscle]?.exercises.append(info.name) }
                    last[muscle] = max(last[muscle] ?? date, date)
                }
            }
        }
    }
}
