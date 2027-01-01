/// Times are epoch milliseconds. While paused, the stopwatch's pause instant
/// is also the reference for rest. Only the transition to zero is saved.
public struct WorkoutRest: Codable, Equatable, Sendable {
    public let sequence: Int64
    public let deadline: Int64
    public let label: String
    // Absent for a running rest, including sessions written by earlier W2 builds.
    private var expired: Bool?
    public var isExpired: Bool { expired == true }
    public var alertKey: String { "\(sequence)-\(deadline)" }

    init(sequence: Int64, deadline: Int64, label: String) {
        self.sequence = sequence
        self.deadline = deadline
        self.label = label
    }

    public func completed() -> Self {
        var copy = self
        copy.expired = true
        return copy
    }

    public func remainingMs(at now: Int64) -> Int64 {
        isExpired || now >= deadline ? 0 : deadline - now
    }

    public func resumed(from pause: Int64, at now: Int64) -> Self {
        let left = remainingMs(at: pause)
        guard left > 0 else { return completed() }
        return Self(sequence: sequence, deadline: now + left, label: label)
    }

    /// Web's adjustRest: any number of taps, with no upper limit. Taking off
    /// more than is left ends the rest now.
    public func adjusted(bySeconds seconds: Int64, at now: Int64) -> Self {
        Self(sequence: sequence, deadline: max(now, deadline + seconds * 1000), label: label)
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
        guard authorized, let rest, rest.remainingMs(at: now) > 0 else {
            return pending == nil ? .keep : .cancel
        }
        let key = rest.alertKey
        if pending == key { return .keep }
        return .schedule(key: key, afterMs: rest.remainingMs(at: now))
    }
}
