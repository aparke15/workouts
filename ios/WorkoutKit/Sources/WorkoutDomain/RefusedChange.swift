import Foundation

/// One change the server would not store (web `RefusedRecord`), with what
/// the Account tab says about it. Holds a name or date, never the record.
public struct RefusedChange: Sendable, Equatable, Identifiable {
    public enum Reason: Sendable, Equatable {
        case tooLarge
        /// Programs and days belong to the trainer.
        case trainerOnly
        /// Workout notes belong to the client.
        case clientOnly
        /// The whole push was refused for this row (42501).
        case role
        case unreadable

        /// The wording `push_records` and Replicator use. Anything else is
        /// a record the server could not read, as on web.
        public init(server text: String) {
            self = switch text {
            case "too large": .tooLarge
            case "only the trainer can change programs": .trainerOnly
            case "only your client writes their workout notes": .clientOnly
            case "not allowed for this role": .role
            default: .unreadable
            }
        }

        public var text: String {
            switch self {
            case .tooLarge: "too large to save to the server"
            case .trainerOnly: "only your trainer can change programs"
            case .clientOnly: "only your client can write their workout notes"
            case .role: "you don’t have permission to change it in this space"
            case .unreadable: "the server can’t read it"
            }
        }
    }

    public struct ID: Hashable, Sendable {
        let kind: RecordKind
        let key: RecordKey
    }

    public let id: ID
    public let subject: String
    public let reason: Reason
    /// The change was a deletion, so the item no longer shows in the app.
    public let deleted: Bool

    public init(kind: RecordKind, row: RecordValue, reason: String) {
        id = ID(kind: kind, key: row.id)
        subject = Self.describe(kind, row)
        self.reason = Reason(server: reason)
        deleted = row.has("deletedAt")
    }

    public var text: String {
        let what = deleted ? "deleting " + subject : subject
        return what.prefix(1).uppercased() + what.dropFirst() + ": " + reason.text
    }

    /// Web `describeRecord`.
    public static func describe(_ kind: RecordKind, _ row: RecordValue) -> String {
        let title = (row["name"].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.isEmpty ? "" : " “\(title)”"
        let date = row["date"].text.map { " on " + $0 } ?? ""
        return switch kind {
        case .programs: "the program" + name
        case .days: "the day" + name
        case .exercises: "the exercise" + name
        case .setPlans: "a planned set"
        case .setLogs: "a logged set"
        case .exerciseNotes: "a workout note"
        case .noteReplies: "a reply to a workout note"
        case .workouts: "a workout"
        case .programStates: "a program’s status"
        case .bodyEntries: "the weigh-in" + date
        case .accountSettings: "your settings"
        case .timers: "the timer" + name
        case .checkIns: "a check-in"
        }
    }
}
