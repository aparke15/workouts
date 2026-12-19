import Foundation

/// Catalog metadata is never put into a space. Only the selected exercises,
/// day notes and program structure become records.
public struct BuiltinTemplate: Identifiable, Hashable, Sendable {
    public struct Day: Hashable, Sendable {
        public let name, type: String
        public let notes: String?
        public let moves: [RecordValue]

        public var groups: [[RecordValue]] {
            var result = [[RecordValue]]()
            for move in moves {
                if result.last?.last?["supersetWithNext"] == true {
                    result[result.count - 1].append(move)
                } else {
                    result.append([move])
                }
            }
            return result
        }

        public var minutes: Int {
            var seconds = 0.0
            var rest = 0
            for group in groups {
                rest = group.compactMap { $0["restSeconds"].int }.max() ?? 0
                seconds += Double(rest * (group.compactMap { $0["defaultSets"].int }.max() ?? 0))
                for move in group {
                    let work: Double
                    if move.phoneMetric == .interval {
                        work = Double(IntervalTimer(move["timer"])?.seconds ?? 0)
                    } else {
                        let once = move.phoneMetric == .time ? RepRange(move["repRange"].text ?? "")?.maximum ?? 0 : 40
                        work = once * (Equipment.perSide(of: move)["amount"] == true ? 2 : 1)
                    }
                    seconds += work * Double(move["defaultSets"].int ?? 0)
                    if move.phoneMetric == .weighted { seconds += 60 }
                }
            }
            return max(5, Int(((seconds - Double(rest)) / 300).rounded()) * 5)
        }
    }

    public struct Lift: Identifiable, Sendable {
        public let id: RecordKey
        public let move: RecordValue
        public fileprivate(set) var days: [String]
    }

    public let id, name, summary, level: String
    public let about: String?
    public let type: ProgramType
    public let weeks: Int?
    public let equipment: [String]
    public let days: [Day]

    public var duration: String {
        let times = days.map(\.minutes)
        guard let low = times.min(), let high = times.max() else { return "" }
        if high - low > 15 { return "~\(low)-\(high) min" }
        let mean = Double(times.reduce(0, +)) / Double(times.count)
        return "~\(Int((mean / 5).rounded()) * 5) min"
    }

    public enum Gear: String, CaseIterable, Sendable { case dumbbells, none = "no equipment" }

    public func matches(dayCount: Int? = nil, level: String? = nil, gear: Gear? = nil, short: Bool = false) -> Bool {
        if let dayCount, dayCount != days.count { return false }
        if let level, level != self.level { return false }
        if short, days.first?.minutes ?? 0 > 30 { return false }
        guard let gear else { return true }
        return equipment.allSatisfy { $0 == "bodyweight" || (gear == .dumbbells && $0 == "dumbbell") }
    }

    public static func progression(_ move: RecordValue, unit: String) -> RecordValue {
        let p = move["progression"]
        guard unit == "kg", p["unit"] == "lb", let pounds = p["increment"].number else { return p }
        let kg = pounds > 0 ? max(1.25, (pounds * 0.45359237 / 1.25).rounded() * 1.25) : 0
        return ["type": p["type"], "unit": "kg", "increment": .numeric(kg)]
    }

    public var lifts: [Lift] {
        var result = [Lift]()
        for day in days {
            for move in day.moves where move.phoneMetric == .weighted {
                let key = Self.liftKey(move)
                if let i = result.firstIndex(where: { $0.id == key }) {
                    if !result[i].days.contains(day.name) { result[i].days.append(day.name) }
                } else {
                    result.append(Lift(id: key, move: move, days: [day.name]))
                }
            }
        }
        return result
    }

    package static func liftKey(_ move: RecordValue) -> RecordKey {
        RepsHistory.key(move["name"].text ?? "", metric: "weight_reps")
    }

    private static func load(_ key: String) -> [Self] {
        guard let url = Bundle.module.url(forResource: "builtin-templates", withExtension: "json"),
              let file = try? RecordValue(json: Data(contentsOf: url)) else { return [] }
        return (file[key].elements ?? []).compactMap { row in
            guard let id = row["id"].text, let name = row["name"].text, let level = row["level"].text,
                  let summary = row["summary"].text, let gear = row["equipment"].elements else { return nil }
            let type = row["programType"].text.flatMap(ProgramType.init) ?? .strength
            let days: [Day]
            if key == "programs" {
                guard let records = row["days"].elements, row["weeks"].int != nil else { return nil }
                days = records.map { Day(name: $0["name"].text ?? "", type: $0["type"].text ?? "strength",
                                         notes: $0["notes"].text, moves: $0["exercises"].elements ?? []) }
            } else {
                days = [Day(name: name, type: type == .cardio ? "cardio" : "strength",
                            notes: row["about"].text, moves: row["exercises"].elements ?? [])]
            }
            return Self(id: id, name: name, summary: summary, level: level, about: row["about"].text,
                        type: type, weeks: row["weeks"].int, equipment: gear.compactMap(\.text), days: days)
        }
    }

    public static let programs = load("programs")
    public static let workouts = load("workouts")
}
