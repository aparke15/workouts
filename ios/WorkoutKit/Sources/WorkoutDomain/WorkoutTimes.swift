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
            pausedMs += max(0, at - pausedAt)
            self.pausedAt = nil
        }
    }
    public func activeMs(at: Int64) -> Int64 { max(0, (pausedAt ?? at) - startedAt - pausedMs) }
    public func finish(at: Int64) -> WorkoutTimes {
        WorkoutTimes(startedAt: Double(startedAt), endedAt: Double(pausedAt ?? at), activeMs: Double(activeMs(at: at)))
    }
}

public struct WorkoutTimes: Sendable, Equatable {
    public static let maxActive: Int64 = 7 * 86_400_000
    // Imported workouts and edits can contain fractional milliseconds.
    public let startedAt, endedAt, activeMs: Double
    public init(startedAt: Double, endedAt: Double, activeMs: Double) {
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.activeMs = activeMs
    }
    public func retimed(start: Double? = nil, end: Double? = nil, active: Double? = nil) -> Self {
        let a = start ?? startedAt
        let b = end ?? endedAt
        return Self(
            startedAt: a, endedAt: b, activeMs: active ?? (a != startedAt || b != endedAt ? max(0, b - a) : activeMs))
    }
    public func problem(at: Double) -> String? {
        guard startedAt.isFinite, endedAt.isFinite, activeMs.isFinite else { return "enter a start, an end and a time" }
        if endedAt < startedAt { return "it has to end after it starts" }
        if endedAt > at { return "it can't end in the future" }
        if activeMs < 0 { return "the time can't be negative" }
        if activeMs > endedAt - startedAt { return "the time is longer than from start to end" }
        if activeMs > Double(Self.maxActive) { return "a workout can be at most a week long" }
        return nil
    }
}

public struct LocalDates: Sendable {
    public let calendar: Calendar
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
    /// The seven days from `start`, a weekStart.
    public func week(from start: Int64) -> [Int64] {
        (0..<7).map { milliseconds(calendar.date(byAdding: .day, value: $0, to: date(start))!) }
    }
    func daysBetween(_ then: Int64, _ now: Int64) -> Int {
        calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date(then)), to: calendar.startOfDay(for: date(now))
        ).day!
    }
}

extension WorkoutTimes {
    public func applying(_ change: RecordValue) -> Self {
        retimed(start: change["startedAt"].number, end: change["endedAt"].number, active: change["activeMs"].number)
    }
    public var fields: RecordValue.Fields {
        ["startedAt": .numeric(startedAt), "endedAt": .numeric(endedAt), "activeMs": .numeric(activeMs)]
    }
}

/// The editor shows wall times to the minute. Preserve the original instants
/// (including seconds and the second occurrence of a repeated hour) until
/// either endpoint changes, then interpret both displayed values together.
public struct WorkoutTimeDraft: Sendable {
    private let original: WorkoutTimes
    private let originalStart, originalEnd: String
    public let dates: LocalDates
    public var start, end: String
    public var minutes: String?

    public init(_ times: WorkoutTimes, dates: LocalDates) {
        self.original = times
        self.dates = dates
        func input(_ value: Double) -> String {
            guard abs(value) <= 8_640_000_000_000_000 else { return "" }
            return dates.localInput(Int64(value))
        }
        originalStart = input(times.startedAt)
        originalEnd = input(times.endedAt)
        start = originalStart
        end = originalEnd
    }

    private var moved: Bool { start != originalStart || end != originalEnd }

    public var changed: Bool { moved || minutes != nil }

    public var times: WorkoutTimes {
        let duration = minutes.map {
            let input = $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
            return ((Double(input) ?? .nan) * 60_000).rounded()
        }
        guard moved else { return original.retimed(active: duration) }
        guard let a = dates.fromLocalInput(start), let b = dates.fromLocalInput(end),
              dates.localInput(a).prefix(10) == start.prefix(10), dates.localInput(b).prefix(10) == end.prefix(10),
              start.count == 16, end.count == 16 else { return original.retimed(active: .nan) }
        return original.retimed(start: Double(a), end: Double(b), active: duration)
    }
}

extension WorkoutTimes {
    public init?(workout: RecordValue) {
        guard let a = workout["startedAt"].number, let b = workout["endedAt"].number,
              let active = workout["activeMs"].number,
              (0...8_640_000_000_000_000).contains(a), (0...8_640_000_000_000_000).contains(b) else { return nil }
        self.init(startedAt: a, endedAt: b, activeMs: active)
    }
}
