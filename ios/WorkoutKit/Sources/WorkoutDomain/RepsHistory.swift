/// Histories used by Progress, goal editors and the interval logger. A web history key can span
/// several metrics. The newest exercise determines how to suggest goals.
public struct RepsHistory: Identifiable, Sendable {
    public struct Session: Identifiable, Sendable {
        public let id: RecordKey
        public let program: String
        public let week: Int
        public let date: Double
        public let logs: [RecordValue]
        public let metric: String
        public let perSide: Bool
        public let weightPerSide: Bool
        public let sourceUnit: String
        public let volume: Double
        public let estimatedMax: Double?
        public let longest: Double?
        public let mostReps: Double?
        public let mostRounds: (rounds: Double, extra: Double?)?
        public let top: Load?
        public var workCount: Int { logs.count { $0["type"] != "warmup" } }

        fileprivate init(_ rows: [RecordValue], exercise: RecordValue, program: RecordValue, unit: String) {
            // Rows arrive in primary key order. Web's date sort is stable.
            id = rows[0].id
            self.program = program["name"].text ?? ""
            week = rows[0]["week"].int ?? 0
            logs = rows.sorted { ($0["date"].number ?? 0) < ($1["date"].number ?? 0) }
            date = logs[0]["date"].number ?? 0
            metric = exercise["metric"].text ?? ""
            let sides = Equipment.perSide(of: exercise)
            perSide = sides["amount"] == true
            weightPerSide = sides["weight"] == true
            sourceUnit = exercise["progression"]["unit"].text ?? ""
            let counted = logs.filter { $0["type"] != "warmup" }
            longest = counted.compactMap { $0["actualTime"].number }.filter { $0 > 0 }.max()
            mostRounds = counted.compactMap { log -> (rounds: Double, extra: Double?)? in
                guard let rounds = log["actualRounds"].number else { return nil }
                return (rounds, log["actualReps"].number)
            }.max { ($0.rounds, $0.extra ?? 0) < ($1.rounds, $1.extra ?? 0) }
            let work = counted.filter { !$0.has("actualRounds") }
            mostReps = work.compactMap { $0["actualReps"].number }.filter { $0 > 0 }.max()
            let from = sourceUnit
            let loads = work.compactMap { row -> Load? in
                guard let weight = row["actualWeight"].number else { return nil }
                // buildHistories converts to the latest exercise's unit and
                // rounds each set before ranking by weight and then reps.
                let rounded = RepsHistory.converted(weight, from: from, to: unit)
                guard rounded > 0 else { return nil }
                return Load(weight: rounded, reps: row["actualReps"].number ?? 0)
            }
            top = loads.max()
            estimatedMax = loads.compactMap(\.estimatedMax).max()
            volume = (loads.reduce(0) { $0 + $1.weight * $1.reps } * 10).rounded() / 10
        }
    }

    public struct Load: Comparable, Sendable {
        public let weight, reps: Double
        public var estimatedMax: Double? {
            guard weight > 0, (1...12).contains(reps) else { return nil }
            let estimate = reps == 1 ? weight : weight * (1 + reps / 30)
            return (estimate * 10).rounded() / 10
        }
        public static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.weight, lhs.reps) < (rhs.weight, rhs.reps)
        }
    }

    static func converted(_ weight: Double, from: String, to: String) -> Double {
        let converted = from == to ? weight : (to == "kg" ? weight * 0.45359237 : weight / 0.45359237)
        return (converted * 10).rounded() / 10
    }

    public let id: RecordKey
    public let name: String
    public let unit: String
    public var topWeight: (weight: Double, reps: Double, weightPerSide: Bool, repsPerSide: Bool)? {
        guard let top = sessions.compactMap(\.top).max(),
              let source = sessions.first(where: { $0.top == top }) else { return nil }
        return (top.weight, top.reps, source.weightPerSide, source.perSide)
    }
    public let metric: String
    public let sessions: [Session]
    public var last: Double? { sessions.first?.mostReps }
    public var best: Double? { sessions.compactMap(\.mostReps).max() }
    public let includesRepsOnly: Bool
    public let mixed: Bool
    public var bestRounds: (rounds: Double, extra: Double?)? {
        sessions.compactMap(\.mostRounds).max { ($0.rounds, $0.extra ?? 0) < ($1.rounds, $1.extra ?? 0) }
    }

    public var longest: Double? { sessions.compactMap(\.longest).max() }
    public var timeSuggestions: (last: Double?, best: Double?) {
        guard metric == "time" else { return (nil, nil) }
        let last = sessions.first?.longest
        return (last, longest == last ? nil : longest)
    }

    /// The reps portion of web quickFills. A weighted head ranks by
    /// load, but the reps-only goal editor never receives that load.
    public var suggestions: (last: Double?, best: Double?) {
        switch metric {
        case "reps_only": return (last, best == last ? nil : best)
        case "weight_reps":
            let recent = sessions.first?.top
            let heaviest = sessions.compactMap(\.top).max()
            return (recent?.reps, heaviest == recent ? nil : heaviest?.reps)
        default: return (nil, nil)
        }
    }

    public static func key(_ name: String, metric: String = "reps_only") -> RecordKey {
        if let entry = ExerciseLibrary.builtIn.find(name), entry.metric == metric {
            return RecordKey(ExerciseLibrary.key(entry.name))
        }
        return RecordKey(ExerciseLibrary.key(name))
    }

    // Keep primary-key order for equal dates, and let a newer skip supersede an actual.
    package static func completedLogs(_ logs: [RecordValue], programs: Set<RecordKey>) -> [RecordValue] {
        let training = logs.filter { !$0.has("deletedAt") && $0["programId"].key.map(programs.contains) == true }
        let latest = Dictionary(training.map { ($0["setPlanId"], $0) }, uniquingKeysWith: { a, b in
            (a["updatedAt"].number ?? 0, a.id) > (b["updatedAt"].number ?? 0, b.id) ? a : b
        })
        let winners = training.filter { latest[$0["setPlanId"]]?.id == $0.id }
        return DeviceCopy.countedOnce(winners).filter { $0["done"] == true }
    }

    package static func histories(live: [RecordKey: RecordValue], exercises: [RecordValue], winners: [RecordValue]) -> [Self] {
        let eligible = exercises.filter {
            $0["name"].text != nil && $0["programId"].key.flatMap { live[$0] }?["isTemplate"] == false
        }
        let completed = Dictionary(grouping: winners) { $0["exerciseId"] }
        let groups = Dictionary(grouping: eligible) { key($0["name"].text ?? "", metric: $0["metric"].text ?? "") }
        return groups.compactMap { key, members -> Self? in
            guard let head = members.max(by: { ($0["updatedAt"].number ?? 0) < ($1["updatedAt"].number ?? 0) }),
                  let name = head["name"].text, let metric = head["metric"].text,
                  let unit = head["progression"]["unit"].text else { return nil }
            var sessions = [Session]()
            for exercise in members {
                guard let id = exercise["programId"].key, let program = live[id],
                      let sets = completed[exercise["id"]] else { continue }
                for rows in Dictionary(grouping: sets, by: { $0["week"] }).values {
                    sessions.append(Session(rows, exercise: exercise, program: program, unit: unit))
                }
            }
            guard !sessions.isEmpty else { return nil }
            sessions.sort { ($0.date, $0.id) > ($1.date, $1.id) }
            let scalars = name.unicodeScalars
            guard let start = scalars.firstIndex(where: { !isWebWhitespace($0.value) }),
                  let end = scalars.lastIndex(where: { !isWebWhitespace($0.value) }) else { return nil }
            return Self(id: key, name: String(scalars[start...end]), unit: unit, metric: metric, sessions: sessions,
                        includesRepsOnly: members.contains { $0.phoneMetric == .repsOnly },
                        mixed: members.contains { $0["metric"].text != metric })
        }.sorted { ($0.sessions[0].date, $0.id) > ($1.sessions[0].date, $1.id) }
    }
}
