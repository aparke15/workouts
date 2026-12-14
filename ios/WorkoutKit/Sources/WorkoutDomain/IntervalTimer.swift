import Foundation

/// A validated timeline, in seconds. Repeat and round numbers start at one.
public struct IntervalTimer: Sendable {
    public struct Phase: Sendable {
        public let kind: String
        public let seconds, block, repetition, repeats: Int
        public let round, rounds: Int?
        public let label: String?
    }
    public let phases: [Phase]
    public let seconds: Int
    public let resultKind: String
    public let emomRounds: Int

    public init?(_ timer: RecordValue, countdown: Int = 0) {
        guard let blocks = timer["blocks"].elements, (1...30).contains(blocks.count),
            let repeats = timer["repeat"].int, (1...20).contains(repeats),
            let between = timer["restBetween"].int, (0...3600).contains(between)
        else { return nil }
        var phases = [Phase]()
        func add(
            _ kind: String, _ duration: Int, _ index: Int, _ repetition: Int, _ label: String?, _ round: Int? = nil,
            _ rounds: Int? = nil
        ) {
            if duration > 0 {
                phases.append(
                    Phase(
                        kind: kind, seconds: duration, block: index, repetition: repetition, repeats: repeats,
                        round: round, rounds: rounds, label: label))
            }
        }
        for r in 1...repeats {
            for (i, b) in blocks.enumerated() {
                guard b["label"].optional({ $0.stringLength(60) }), let kind = b["kind"].text else { return nil }
                let trimmed = b["label"].text?.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = trimmed == "" ? nil : trimmed
                switch kind {
                case "tabata", "emom":
                    let tabata = kind == "tabata"
                    guard let n = b["rounds"].int, (1...100).contains(n),
                        let work = b[tabata ? "work" : "every"].int, (1...3600).contains(work),
                        !tabata || b["rest"].whole(0, 3600)
                    else { return nil }
                    for j in 1...n {
                        add(tabata ? "work" : "emom", work, i, r, label, j, n)
                        if tabata { add("rest", b["rest"].int!, i, r, label, j, n) }
                    }
                case "amrap", "work", "rest":
                    guard let time = b["time"].int, (1...3600).contains(time) else { return nil }
                    add(kind, time, i, r, label)
                default: return nil
                }
            }
            if r < repeats { add("rest", between, -1, r, "rest between rounds") }
        }
        while phases.count > 1 && phases.last?.kind == "rest" { phases.removeLast() }
        guard phases.reduce(0, { $0 + $1.seconds }) <= 14400 else { return nil }
        if countdown > 0 {
            while phases.last?.kind == "rest" { phases.removeLast() }
            phases.insert(
                Phase(
                    kind: "ready", seconds: countdown, block: -1, repetition: 1, repeats: repeats, round: nil,
                    rounds: nil, label: nil), at: 0)
        }
        self.phases = phases
        seconds = phases.reduce(0) { $0 + $1.seconds }
        emomRounds = phases.filter { $0.kind == "emom" }.count
        let work = blocks.filter { $0["kind"] != "rest" }
        resultKind =
            work.count == 1 && work[0]["kind"].oneOf(["amrap", "emom", "tabata"]) ? work[0]["kind"].text! : "time"
    }

    public func position(at elapsed: Double) -> (index: Int, into: Double, left: Double, remaining: Double, done: Bool)
    {
        var start = 0.0
        for (i, p) in phases.enumerated() {
            let end = start + Double(p.seconds)
            if elapsed < end { return (i, elapsed - start, end - elapsed, Double(seconds) - elapsed, false) }
            start = end
        }
        return (max(0, phases.count - 1), Double(phases.last?.seconds ?? 0), 0, 0, true)
    }
}
