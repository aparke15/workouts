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
    public let countdown: Int
    public let combinedWorkoutView: Bool
    fileprivate let space: ShownSpace
    fileprivate let connection: UUID
    fileprivate let row: RecordValue
}

public enum PreferenceChange: Sendable, Equatable {
    case unit(String)
    case mark(CalendarMark)

    fileprivate var field: String {
        switch self {
        case .unit: "unit"
        case .mark: "mark"
        }
    }

    fileprivate var value: RecordValue {
        switch self {
        case .unit(let unit): .string(unit)
        case .mark(let mark): mark.value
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
        }
        let old = try settingsRow() ?? .null
        let deleted = old.has("deletedAt")
        guard deleted == review.row.has("deletedAt"), old[change.field] == review.row[change.field]
        else { throw PreferenceError.stale }
        if !deleted && old[change.field] == value { return }
        var fields = deleted ? [:] : old.fields ?? [:]
        fields[change.field] = value
        fields["id"] = "settings"
        fields["createdAt"] = old.fields?["createdAt"] ?? stamp.time
        fields["updatedAt"] = stamp.time
        try write(.accountSettings, .object(fields))
    }
}
