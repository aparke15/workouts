import Foundation

public protocol WorkoutClock: Sendable {
    var now: Date { get }
}

public protocol WorkoutCalendar: Sendable {
    func startOfDay(for date: Date) -> Date
}

extension Calendar: WorkoutCalendar {}

public protocol IDSource: Sendable {
    func nextID() -> String
}

public struct WorkoutStart: Equatable, Sendable {
    public let id: String
    public let startedAt: Date
    public let startOfDay: Date

    public init(clock: some WorkoutClock, calendar: some WorkoutCalendar, ids: some IDSource) {
        id = ids.nextID()
        startedAt = clock.now
        startOfDay = calendar.startOfDay(for: startedAt)
    }
}
