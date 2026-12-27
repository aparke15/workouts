import Foundation

/// A validated timeline, in seconds. Repeat and round numbers start at one.
public struct IntervalTimer: Sendable {
    /// Get-ready choices shared by Account, Timers and the per-set override.
    public static let countdownOptions = [0, 3, 5, 10]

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

extension IntervalTimer {
    public static func duration(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let m = value.wholeMatch(of: /([0-9]{1,3}):([0-5][0-9])/) {
            return Int(m.1)! * 60 + Int(m.2)!
        }
        if let m = value.wholeMatch(of: /([0-9]{1,4})\s*(?:s|sec|secs|seconds?)?/) { return Int(m.1) }
        if let m = value.wholeMatch(of: /([0-9]{1,3}(?:\.[0-9]+)?)\s*(?:m|min|mins|minutes?)/),
           let minutes = Double(m.1) { return Int((minutes * 60).rounded()) }
        return nil
    }

    public static func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Same prescription summary used for the web exercise's repRange.
    public func describe(_ timer: RecordValue) -> String {
        func duration(_ n: Int) -> String {
            if n < 60 { return "\(n)s" }
            return n % 60 == 0 ? "\(n / 60) min" : Self.clock(n)
        }
        guard let blocks = timer["blocks"].elements, let b = blocks.first, let count = timer["repeat"].int
        else { return "" }
        let label = b["label"].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = label.isEmpty ? "" : " \(label)"
        let detail: String
        switch b["kind"] {
        case "tabata": detail = "tabata\(name) \(b["work"].int ?? 0)/\(b["rest"].int ?? 0) × \(b["rounds"].int ?? 0)"
        case "emom":
            let every = b["every"].int ?? 0
            detail = (every == 60 ? "EMOM" : "every \(duration(every))") + name + " × \(b["rounds"].int ?? 0)"
        case "amrap": detail = "AMRAP\(name) \(duration(b["time"].int ?? 0))"
        default: detail = "\(label.isEmpty ? b["kind"].text ?? "" : label) \(duration(b["time"].int ?? 0))"
        }
        if blocks.count == 1 && count == 1 { return detail }
        let summary = blocks.count == 1 ? detail : "\(blocks.count) blocks"
        let total = seconds >= 60 ? "\((seconds + 30) / 60) min" : "\(seconds)s"
        return summary + (count > 1 ? " × \(count)" : "") + " · " + total
    }
}
