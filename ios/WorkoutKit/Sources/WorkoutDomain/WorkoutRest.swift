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

/// Reconcile one system request with the latest committed rest. Relaunching
/// never adds a second request for the same deadline or replays an expired one.
public enum RestAlertAction: Equatable, Sendable {
    case keep
    case cancel
    case schedule(key: String, afterMs: Int64)

    public static func reconcile(rest: WorkoutRest?, at now: Int64, authorized: Bool,
                                 pending: String?) -> Self {
        guard authorized, let rest, rest.deadline > now else {
            return pending == nil ? .keep : .cancel
        }
        let key = "\(rest.sequence)-\(rest.deadline)"
        if pending == key { return .keep }
        return .schedule(key: key, afterMs: rest.remainingMs(at: now))
    }
}
