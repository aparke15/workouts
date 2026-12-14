import Foundation

public struct WorkoutStopwatch: Sendable {
    public let startedAt: Int64
    public private(set) var pausedAt: Int64?
    public private(set) var pausedMs: Int64
    public init(startedAt: Int64, pausedAt: Int64? = nil, pausedMs: Int64 = 0) {
        self.startedAt = startedAt
        self.pausedAt = pausedAt
        self.pausedMs = pausedMs
    }
    public mutating func pause(at: Int64) {
        if pausedAt == nil { pausedAt = at }
    }
    public mutating func resume(at: Int64) {
        if let pausedAt {
            pausedMs += at - pausedAt
            self.pausedAt = nil
        }
    }
    public func activeMs(at: Int64) -> Int64 { max(0, (pausedAt ?? at) - startedAt - pausedMs) }
    public func finish(at: Int64) -> WorkoutTimes {
        WorkoutTimes(startedAt: startedAt, endedAt: pausedAt ?? at, activeMs: activeMs(at: at))
    }
}

public struct WorkoutTimes: Sendable, Equatable {
    public static let maxActive: Int64 = 7 * 86_400_000
    public let startedAt, endedAt, activeMs: Int64
    public init(startedAt: Int64, endedAt: Int64, activeMs: Int64) {
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.activeMs = activeMs
    }
    public func retimed(start: Int64? = nil, end: Int64? = nil, active: Int64? = nil) -> Self {
        let a = start ?? startedAt
        let b = end ?? endedAt
        return Self(
            startedAt: a, endedAt: b, activeMs: active ?? (a != startedAt || b != endedAt ? max(0, b - a) : activeMs))
    }
    public func problem(at: Int64) -> String? {
        if endedAt < startedAt { return "it has to end after it starts" }
        if endedAt > at { return "it can't end in the future" }
        if activeMs < 0 { return "the time can't be negative" }
        if activeMs > endedAt - startedAt { return "the time is longer than from start to end" }
        if activeMs > Self.maxActive { return "a workout can be at most a week long" }
        return nil
    }
}

public struct LocalDates: Sendable {
    let calendar: Calendar
    public init(calendar: Calendar) { self.calendar = calendar }
    func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
    func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    func parts(_ ms: Int64) -> DateComponents {
        calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date(ms))
    }
    public func dayKey(_ ms: Int64) -> String {
        let c = parts(ms)
        return "\(c.year!)-\(c.month!)-\(c.day!)"
    }
    public func dateKey(_ ms: Int64) -> String {
        let c = parts(ms)
        return String(format: "%d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    public func localInput(_ ms: Int64) -> String {
        let c = parts(ms)
        return dateKey(ms) + String(format: "T%02d:%02d", c.hour!, c.minute!)
    }
    public func fromLocalInput(_ s: String) -> Int64? {
        guard let m = s.prefixMatch(of: /([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2})/) else { return nil }
        let y = Int(m.1)!
        // Calendar.date normalizes gaps forward and takes the first occurrence in a fold.
        let parts = DateComponents(
            year: y < 100 ? 1900 + y : y, month: Int(m.2), day: Int(m.3), hour: Int(m.4), minute: Int(m.5))
        return calendar.date(from: parts).map(milliseconds)
    }
    public func weekStart(_ ms: Int64) -> Int64 {
        let start = calendar.startOfDay(for: date(ms))
        return milliseconds(
            calendar.date(byAdding: .day, value: 1 - calendar.component(.weekday, from: start), to: start)!)
    }
    func daysBetween(_ then: Int64, _ now: Int64) -> Int {
        calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date(then)), to: calendar.startOfDay(for: date(now))
        ).day!
    }
}

extension WorkoutTimes {
    public func applying(_ change: RecordValue) -> Self {
        retimed(
            start: change["startedAt"].int.map(Int64.init), end: change["endedAt"].int.map(Int64.init),
            active: change["activeMs"].int.map(Int64.init))
    }
    public var fields: [String: RecordValue] {
        ["startedAt": .integer(startedAt), "endedAt": .integer(endedAt), "activeMs": .integer(activeMs)]
    }
}
