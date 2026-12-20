import Foundation

/// A weigh-in is keyed by the day the user picked, never by the save timestamp.
public struct BodyDay: Sendable {
    public let calendar: Calendar
    public init(zone: TimeZone) {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = zone
        calendar = value
    }

    public func key(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public func start(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...9999).contains(parts[0]), (1...12).contains(parts[1]),
              (1...31).contains(parts[2]),
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
              self.key(date) == key else { return nil }
        return calendar.startOfDay(for: date)
    }
}

public struct BodyTrend: Sendable {
    public struct Point: Sendable {
        public let day: String
        public let date: Date
        public let weight, average: Double
    }

    public let weighed: [Point]
    /// All weigh-ins contribute to the mean, but each date has one chart position.
    public let chartPoints: [Point]
    public let fat: (date: Date, value: Double)?
    public let change: Double?

    // JavaScript Math.round breaks ties towards positive infinity, even for losses.
    private static func tenth(_ value: Double) -> Double {
        let scaled = value * 10
        let lower = floor(scaled)
        return (lower + (scaled - lower >= 0.5 ? 1 : 0)) / 10
    }

    public init(rows: [RecordValue], unit: String, days: BodyDay) {
        var weights = [(day: String, date: Date, value: Double)]()
        var latestFat: (Date, Double)?
        let live = rows.filter { !$0.has("deletedAt") }.sorted { ($0["date"].text ?? "") < ($1["date"].text ?? "") }
        for row in live {
            guard let day = row["date"].text, let date = days.start(day) else { continue }
            if let value = row["bodyFat"].number { latestFat = (date, value) }
            if let raw = row["weight"].number {
                let value = row["unit"].text == unit ? raw : (unit == "kg" ? raw * 0.45359237 : raw / 0.45359237)
                weights.append((day, date, value))
            }
        }
        fat = latestFat
        var points = [Point]()
        var daily = [Point]()
        var first = 0, index = 0
        // Match bodyTrend's half-day allowance around local midnights across DST.
        // Group equal dates before averaging (legacy backups can contain aliases).
        while index < weights.count {
            let date = weights[index].date
            var end = index + 1
            while end < weights.count && weights[end].date == date { end += 1 }
            while date.timeIntervalSince(weights[first].date) >= 6.5 * 86400 { first += 1 }
            let total = weights[first..<end].reduce(0.0) { $0 + $1.value }
            let mean = Self.tenth(total / Double(end - first))
            for row in weights[index..<end] {
                points.append(Point(day: row.day, date: date, weight: Self.tenth(row.value), average: mean))
            }
            daily.append(points[end - 1])
            index = end
        }
        weighed = points
        chartPoints = daily
        if let last = points.last, let prior = points.last(where: { last.date.timeIntervalSince($0.date) >= 29.5 * 86400 }) {
            change = Self.tenth(last.average - prior.average)
        } else {
            change = nil
        }
    }
}
