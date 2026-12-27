import Foundation

extension Calendar {
    // Both Progress sections use Sunday, regardless of the device's first weekday.
    func progressWeek(at date: Date, back: Int = 0) -> Date {
        let sunday = dateInterval(of: .weekOfYear, for: date)?.start ?? startOfDay(for: date)
        return startOfDay(for: self.date(byAdding: .weekOfYear, value: -back, to: sunday) ?? sunday)
    }
}

/// Preaggregate once per history read. The visible window can move at midnight
/// without another SQLite read. A streak can extend beyond the chart.
public struct WeeklyProgress: Sendable {
    public struct Week: Sendable {
        public let start: Date
        public fileprivate(set) var workouts = 0
        public fileprivate(set) var sets = 0
        public fileprivate(set) var activeMs = 0.0
        public var minutes: Int { Int((activeMs / 60_000).rounded()) }
        public var duration: String {
            minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
        }
        public var totals: String {
            "\(workouts) workout\(workouts == 1 ? "" : "s") · \(sets) set\(sets == 1 ? "" : "s") · \(duration)"
        }
    }

    private let calendar: Calendar
    private var weeks = [Date: Week]()

    /// Winners have already passed the live program and latest-per-plan
    /// filters. Unlike muscle credit, a set doesn't require an exercise row.
    package init(dates: LocalDates, live: Set<RecordKey>, workouts: [RecordValue], completed: [RecordValue]) {
        var local = dates.calendar
        local.firstWeekday = 1
        calendar = local
        func start(_ value: RecordValue) -> Date? {
            guard let ms = value.number, abs(ms) <= 8.64e15 else { return nil }
            return local.progressWeek(at: Date(timeIntervalSince1970: ms.rounded(.towardZero) / 1000))
        }
        let visible = workouts.filter { !$0.has("deletedAt") && $0["programId"].key.map(live.contains) == true }
        for workout in DeviceCopy.countedOnce(visible) {
            guard let key = start(workout["endedAt"]) else { continue }
            weeks[key, default: Week(start: key)].workouts += 1
            weeks[key]?.activeMs += workout["activeMs"].number ?? 0
        }
        for log in completed where log["type"] != "warmup" {
            guard let key = start(log["date"]) else { continue }
            weeks[key, default: Week(start: key)].sets += 1
        }
    }

    public func summary(at now: Date) -> (weeks: [Week], streak: Int) {
        let visible = (0..<MuscleHistory.weekCount).reversed().map { back in
            let key = calendar.progressWeek(at: now, back: back)
            return weeks[key] ?? Week(start: key)
        }
        // Leave this week open until Sunday if there's no workout yet.
        let first = visible.last?.workouts == 0 ? 1 : 0
        var streak = 0
        while streak < weeks.count,
              let week = weeks[calendar.progressWeek(at: now, back: first + streak)], week.workouts > 0 {
            streak += 1
        }
        return (visible, streak)
    }
}
