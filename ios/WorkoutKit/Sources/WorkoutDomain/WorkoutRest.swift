/// Times are epoch milliseconds. While paused, the stopwatch's pause instant
/// is also the reference for rest. No tick or lifecycle callback edits either.
public struct WorkoutRest: Codable, Equatable, Sendable {
    public let sequence: Int64
    public let deadline: Int64
    public let label: String

    public func remainingMs(at now: Int64) -> Int64 {
        max(0, deadline - now)
    }

    public func resumed(from pause: Int64, at now: Int64) -> Self? {
        let left = remainingMs(at: pause)
        guard left > 0 else { return nil }
        return Self(sequence: sequence, deadline: now + left, label: label)
    }

    /// Use the pre-write day, as in Logger and afterSet.ts. Skipping and
    /// completing differ in celebration only. An edit preserves the old rest.
    public static func after(_ decision: RecordValue, replacing previous: Self?,
                             at now: Int64, sequence: Int64) -> Self? {
        if decision == "keep" { return previous }
        guard let seconds = decision["seconds"].int, (1...3600).contains(seconds),
              let label = decision["label"].text else { return nil }
        return Self(sequence: sequence, deadline: now + Int64(seconds) * 1000, label: label)
    }
}
