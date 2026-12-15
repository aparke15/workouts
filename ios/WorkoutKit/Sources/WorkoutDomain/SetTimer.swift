/// A draft stopwatch for one set. The caller supplies wall time in milliseconds.
/// Only stopping after the countdown produces a fill. Saving is a separate action.
public struct SetTimer: Sendable {
    public enum Cue: Equatable, Sendable { case ready(Int), start, goal }
    private var startsAt: Double?
    public private(set) var elapsed = 0
    public private(set) var remaining = 0
    public private(set) var reached = false
    public var running: Bool { startsAt != nil }

    public init() {}

    public mutating func start(at now: Int64, countdown: Int, goal: Double?) -> [Cue] {
        self = SetTimer()
        startsAt = Double(now) + Double(countdown) * 1000
        return tick(at: now, goal: goal)
    }

    public mutating func tick(at now: Int64, goal: Double?) -> [Cue] {
        guard let startsAt else { return [] }
        let seconds = (Double(now) - startsAt) / 1000
        let previous = remaining
        remaining = max(0, Int((-seconds).rounded(.up)))
        elapsed = max(0, Int(seconds.rounded(.down)))
        if remaining > 0 {
            return remaining <= 3 && previous != remaining ? [.ready(remaining)] : []
        }
        // Web's ceil((startsAt - now) / 1000) is zero only for the
        // first elapsed second. Never replay a missed start on resume.
        var cues: [Cue] = previous > 0 && elapsed == 0 ? [.start] : []
        if !reached, let goal, Double(elapsed) >= goal {
            reached = true
            cues.append(.goal)
        }
        return cues
    }

    public mutating func stop(at now: Int64) -> Int? {
        defer { self = SetTimer() }
        guard let startsAt, Double(now) >= startsAt else { return nil }
        return Int((Double(now) - startsAt) / 1000)
    }

    /// Web Stepper rounds edits to hundredths. Leave the original goal
    /// untouched (imported seconds can have more precision).
    public static func actual(draft: String?, goal: Double?) -> Double? {
        guard let draft else { return goal ?? 0 }
        if draft.isEmpty { return 0 }
        return WeightEntry.parse(draft).map(SetRules.round)
    }

    public static func step(_ seconds: Double, up: Bool) -> Double {
        min(Double(Limits.value), max(0, SetRules.round(seconds + (up ? 5 : -5))))
    }
}
