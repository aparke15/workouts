import Foundation
import WorkoutDomain

public enum PreferenceError: Error, Equatable {
    /// The setting changed since it was shown.
    case stale
    case invalid
}

/// The account settings Account shows (src/db/account.ts defaults: lb,
/// an accent mark, a five second countdown and the programs view).
public struct AccountPreferences: Sendable, Equatable {
    /// "lb" unless kg was chosen.
    public var unit: String { explicitUnit ?? "lb" }
    /// Nil until a unit was chosen on any device.
    public let explicitUnit: String?
    /// Nil until a mark was chosen; the calendar then keeps its plain dot.
    public let storedMark: CalendarMark?
    public var mark: CalendarMark { storedMark ?? .standard }
    /// Get-ready seconds before interval timers and timed sets: 0, 3, 5 or 10.
    public let countdown: Int
    public let combinedWorkoutView: Bool
    /// What the Workout tab shows with several active programs.
    public var workoutView: WorkoutListView { combinedWorkoutView ? .combined : .programs }
    fileprivate let space: ShownSpace
    fileprivate let connection: UUID
    fileprivate let row: RecordValue
}

public enum PreferenceChange: Sendable, Equatable {
    case unit(String)
    case mark(CalendarMark)
    /// The Timers picker writes the same field.
    case countdown(Int)
    /// The Workout tab picker writes the same field.
    case workoutView(WorkoutListView)

    fileprivate var field: String {
        switch self {
        case .unit: "unit"
        case .mark: "mark"
        case .countdown: "countdown"
        case .workoutView: "workoutView"
        }
    }

    fileprivate var value: RecordValue {
        switch self {
        case .unit(let unit): .string(unit)
        case .mark(let mark): mark.value
        case .countdown(let seconds): .integer(Int64(seconds))
        case .workoutView(let view): .string(view.rawValue)
        }
    }
}

extension StoreCommand {
    public func accountPreferences() throws -> AccountPreferences {
        let row = try settingsRow() ?? .null
        let live = row.fields != nil && !row.has("deletedAt")
        let unit = live ? row["unit"].text.flatMap { ["lb", "kg"].contains($0) ? $0 : nil } : nil
        return AccountPreferences(
            explicitUnit: unit, storedMark: live ? CalendarMark(row["mark"]) : nil,
            countdown: try countdownSeconds(), combinedWorkoutView: live && row["workoutView"] == "combined",
            space: space, connection: db.connectionID, row: row)
    }

    /// Saves one setting, keeping every other field of the settings row.
    /// Throws stale when that setting changed after `review` was read.
    public func changePreference(_ change: PreferenceChange, reviewing review: AccountPreferences,
                                 _ stamp: TrainingWrite) throws {
        guard review.space == space, review.connection == db.connectionID else { throw StoreError.wrongSpace }
        let value = change.value
        switch change {
        case .unit(let unit): guard unit == "lb" || unit == "kg" else { throw PreferenceError.invalid }
        case .mark: guard value.validMark else { throw PreferenceError.invalid }
        case .countdown(let seconds):
            guard IntervalTimer.countdownOptions.contains(seconds) else { throw PreferenceError.invalid }
        case .workoutView: break
        }
        let old = try settingsRow() ?? .null
        let deleted = old.has("deletedAt")
        guard deleted == review.row.has("deletedAt"), old[change.field] == review.row[change.field]
        else { throw PreferenceError.stale }
        if !deleted && old[change.field] == value { return }
        try saveSettings([RecordKey(change.field): value], replacing: old, stamp)
    }
}
