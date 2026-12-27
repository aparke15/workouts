public enum SlotID {
    public static let oneOffs: RecordKey = "one-offs"
    public static func plan(_ exercise: RecordKey, week: Int, set: Int) -> RecordKey {
        exercise + RecordKey(":w\(week):s\(set)")
    }
    public static func exerciseNote(_ exercise: RecordKey, week: Int) -> RecordKey {
        exercise + RecordKey(":w\(week):note")
    }
    public static func noteReply(_ exercise: RecordKey, week: Int) -> RecordKey {
        exercise + RecordKey(":w\(week):reply")
    }
    public static func checkIn(_ weekStart: String) -> String { "checkin-\(weekStart)" }
}

/// Declaration order is push order, then account kinds (src/domain/kinds.ts).
public enum RecordKind: String, CaseIterable, Sendable {
    case programs, days, exercises, setPlans, setLogs, exerciseNotes, noteReplies, workouts, programStates
    case bodyEntries, accountSettings, timers, checkIns

    public enum Role: String, Sendable { case structure, log, state }
    public var role: Role? {
        switch self {
        case .programs, .days, .exercises, .setPlans: .structure
        case .setLogs, .exerciseNotes, .noteReplies, .workouts: .log
        case .programStates: .state
        default: nil
        }
    }
    public var clientWritable: Bool { role != nil && self != .noteReplies }
    public var trainerWritable: Bool { self != .exerciseNotes }
    public var noun: String {
        switch self {
        case .programs: "a program"
        case .days: "a day"
        case .exercises: "an exercise"
        case .setPlans: "a set plan"
        case .setLogs: "a set log"
        case .exerciseNotes: "an exercise note"
        case .noteReplies: "a note reply"
        case .workouts: "a workout"
        case .programStates: "a program state"
        case .bodyEntries: "a body weight entry"
        case .accountSettings: "account settings"
        case .timers: "a timer"
        case .checkIns: "a check-in"
        }
    }

    /// Field order determines the order of ID draws during a program import.
    public var references: [(String, RecordKind)] {
        switch self {
        case .exercises: [("dayId", .days), ("replacedById", .exercises), ("swapOf", .exercises)]
        case .setPlans, .exerciseNotes, .noteReplies: [("exerciseId", .exercises)]
        case .setLogs: [("exerciseId", .exercises), ("setPlanId", .setPlans)]
        case .workouts: [("dayId", .days)]
        case .programStates: [("after", .programs)]
        default: []
        }
    }

    public func program(of row: RecordValue) -> RecordKey? {
        row[self == .programs ? "id" : "programId"].key
    }

    public var hasSlot: Bool { self == .setPlans || self == .exerciseNotes || self == .noteReplies }
    public func slotID(of row: RecordValue) -> RecordKey? {
        guard let ex = row["exerciseId"].key, let week = row["week"].int else { return nil }
        switch self {
        case .setPlans: return row["setNumber"].int.map { SlotID.plan(ex, week: week, set: $0) }
        case .exerciseNotes: return SlotID.exerciseNote(ex, week: week)
        case .noteReplies: return SlotID.noteReply(ex, week: week)
        default: return nil
        }
    }
}
