/// Reps-only exercise history, independent of the workout calendar.
/// A session is one exercise record and week, even across multiple visits.
public struct RepsHistory: Identifiable, Sendable {
    public struct Session: Identifiable, Sendable {
        public let id: RecordKey
        public let program: String
        public let week: Int
        public let date: Double
        public let logs: [RecordValue]
        public let perSide: Bool

        public var mostReps: Double? {
            logs.compactMap { log -> Double? in
                guard log["type"] != "warmup", !log.has("actualRounds"),
                      let count = log["actualReps"].number, count > 0 else { return nil }
                return count
            }.max()
        }
    }

    public let id: RecordKey
    public let name: String
    public let sessions: [Session]
    public var last: Double? { sessions.first?.mostReps }
    public var best: Double? { sessions.compactMap(\.mostReps).max() }

    public static func key(_ name: String) -> RecordKey {
        if let entry = ExerciseLibrary.builtIn.find(name), entry.metric == PhoneMetric.repsOnly.rawValue {
            return RecordKey(ExerciseLibrary.key(entry.name))
        }
        return RecordKey(ExerciseLibrary.key(name))
    }

    package static func histories(programs: [RecordValue], exercises: [RecordValue], logs: [RecordValue]) -> [Self] {
        let live = Dictionary(uniqueKeysWithValues: programs.filter {
            !$0.has("deletedAt") && $0["isTemplate"] == false
        }.map { ($0.id, $0) })
        // Archived exercises can still supply a name. Never merge a
        // same-named weighted movement into a reps-only history.
        let source = exercises.filter {
            $0.phoneMetric == .repsOnly && $0["name"].text != nil && $0["programId"].key.flatMap { live[$0] } != nil
        }
        guard !source.isEmpty else { return [] }
        let latest = Dictionary(logs.filter { !$0.has("deletedAt") }.map { ($0["setPlanId"], $0) },
                                uniquingKeysWith: { a, b in
            (a["updatedAt"].number ?? 0, a.id) > (b["updatedAt"].number ?? 0, b.id) ? a : b
        })
        let completed = Dictionary(grouping: latest.values.filter { $0["done"] == true }) { $0["exerciseId"] }
        let grouped = Dictionary(grouping: source) { key($0["name"].text ?? "") }
        return grouped.compactMap { key, exercises -> Self? in
            var sessions = [Session]()
            for exercise in exercises {
                guard let id = exercise["programId"].key, let program = live[id],
                      let sets = completed[exercise["id"]] else { continue }
                let own = sets.filter { $0["programId"].key == id }
                let perSide = Equipment.perSide(of: exercise)["amount"] == true
                for (week, rows) in Dictionary(grouping: own, by: { $0["week"].int ?? 0 }) {
                    let sorted = rows.sorted { ($0["date"].number ?? 0, $0.id) < ($1["date"].number ?? 0, $1.id) }
                    guard let first = sorted.first else { continue }
                    sessions.append(Session(id: first.id, program: program["name"].text ?? "", week: week,
                                            date: first["date"].number ?? 0, logs: sorted, perSide: perSide))
                }
            }
            guard !sessions.isEmpty, let head = exercises.max(by: {
                ($0["updatedAt"].number ?? 0) < ($1["updatedAt"].number ?? 0)
            }) else { return nil }
            sessions.sort { ($0.date, $0.id) > ($1.date, $1.id) }
            return Self(id: key, name: head["name"].text ?? "", sessions: sessions)
        }.sorted { ($0.sessions[0].date, $0.id) > ($1.sessions[0].date, $1.id) }
    }
}
