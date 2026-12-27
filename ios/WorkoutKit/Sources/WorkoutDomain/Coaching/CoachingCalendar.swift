import Foundation

/// Coaching weeks run Sunday to Saturday in the viewer's local time, like
/// src/domain/clients.ts and checkIns.ts. The caller supplies the calendar
/// and time zone. Weekday numbering is Gregorian (1 is Sunday) whatever the
/// locale's first weekday.
public struct CoachingCalendar: Sendable {
    public static let dayMs: Int64 = 86_400_000
    public static let weekMs: Int64 = 7 * 86_400_000

    public let calendar: Calendar

    public init(calendar: Calendar) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        gregorian.locale = calendar.locale
        self.calendar = gregorian
    }

    func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
    func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    /// Local midnight of the day containing `ms`.
    public func startOfDay(_ ms: Int64) -> Int64 {
        milliseconds(calendar.startOfDay(for: date(ms)))
    }

    /// The local Sunday midnight starting the week containing `ms`.
    public func startOfWeek(_ ms: Int64) -> Int64 {
        let midnight = calendar.startOfDay(for: date(ms))
        let weekday = calendar.component(.weekday, from: midnight)
        let sunday = calendar.date(byAdding: .day, value: -(weekday - 1), to: midnight) ?? midnight
        return milliseconds(calendar.startOfDay(for: sunday))
    }

    /// The Sunday a week earlier, by calendar date, so daylight saving does not shift it.
    public func weekBefore(_ sunday: Int64) -> Int64 {
        let day = date(sunday)
        let earlier = calendar.date(byAdding: .day, value: -7, to: day) ?? day
        return milliseconds(calendar.startOfDay(for: earlier))
    }

    /// YYYY-MM-DD of the local Sunday starting the week of `ms` (weekStartKey).
    public func weekStartKey(_ ms: Int64) -> String {
        dateKey(startOfWeek(ms))
    }

    /// previousWeekKey: the week before, by calendar date.
    public func previousWeekKey(_ weekStart: String) -> String? {
        guard let start = dayStart(fromKey: weekStart) else { return nil }
        let noon = calendar.date(byAdding: .hour, value: 12, to: date(start)) ?? date(start)
        let earlier = calendar.date(byAdding: .day, value: -7, to: noon) ?? noon
        return weekStartKey(milliseconds(earlier))
    }

    public func dateKey(_ ms: Int64) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date(ms))
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Local midnight of a "y-m-d" key, padded or not (calendar.ts fromKey).
    public func dayStart(fromKey key: String) -> Int64? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let y = parts[0], let m = parts[1], let d = parts[2] else { return nil }
        guard let day = calendar.date(from: DateComponents(year: y, month: m, day: d)) else { return nil }
        return milliseconds(calendar.startOfDay(for: day))
    }

    /// The local date as LocalDates.trainingByDay keys it.
    var localDates: LocalDates { LocalDates(calendar: calendar) }
}
