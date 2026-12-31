import Foundation

/// Role rules shared by every coaching screen. They mirror the server's
/// policies (supabase/schema.sql push_records and the share tables) and
/// never widen them: the server stays the authority. A row a rule refuses
/// is neither written, shown, cached nor exported.
public enum CoachingPolicy {
    /// What this role may write into the shown space (RecordKind.trainerWritable
    /// and clientWritable). Account kinds always belong to the signed-in account.
    public static func mayWrite(_ kind: RecordKind, in space: CoachingSpace) -> Bool {
        if kind.role == nil { return true }
        switch space.role {
        case .client: return kind.clientWritable
        case .trainer: return space.personal ? kind != .noteReplies : kind.trainerWritable
        }
    }

    /// A client may restore or push program structure only into one-off workouts (clientMayPush).
    public static func clientMayPush(_ kind: RecordKind, _ row: RecordValue) -> Bool {
        if kind.role == .structure { return kind.program(of: row) == SlotID.oneOffs }
        return kind.clientWritable
    }

    /// What a trainer reading a client's space may hold in memory. Account
    /// records other than shared body entries and check-ins never cross.
    public static func trainerMayRead(_ kind: RecordKind, bodyShared: Bool, checkInsShared: Bool) -> Bool {
        switch kind {
        case .bodyEntries: return bodyShared
        case .checkIns: return checkInsShared
        case .accountSettings, .timers: return false
        default: return kind.role != nil
        }
    }

    /// A trainer looking at one of their client's spaces replies to workout notes rather than writing them.
    public static func repliesInstead(in space: CoachingSpace) -> Bool { space.isClientSpace }

    /// The person training writes workout notes: a client, or anyone in their own programs.
    public static func writesNotes(in space: CoachingSpace) -> Bool { !space.isClientSpace }

    /// The workout shows an exercise's note thread only between a trainer and
    /// a client: the trainer replies in the client's space, and the client
    /// reads replies in the trainer's. Never in a personal or local space.
    public static func showsNoteThread(in space: CoachingSpace?) -> Bool {
        guard let space else { return false }
        return space.isClientSpace || space.isTrainerSpace
    }

    /// Only a client can share with or leave a trainer.
    public static func mayShare(in space: CoachingSpace) -> Bool { space.isTrainerSpace }

    /// A trainer assigns their own programs. Unlike web, a program shown in a
    /// space where this account is the client is not offered (see trainer-client.md).
    public static func mayAssign(from space: CoachingSpace, accountType: AccountType?) -> Bool {
        accountType == .trainer && space.role == .trainer
    }

    /// Library tags stay home: no tag filter in a client's space (web TagFilter).
    public static func showsTagFilter(in space: CoachingSpace?) -> Bool { space?.isClientSpace != true }
}

/// A client's note and the trainer's reply for one exercise and week.
public struct NoteThread: Sendable, Equatable {
    public let week: Int
    public let note: RecordValue?
    public let reply: RecordValue?

    public init(week: Int, note: RecordValue?, reply: RecordValue?) {
        self.week = week
        self.note = note.flatMap { $0.has("deletedAt") ? nil : $0 }
        self.reply = reply.flatMap { $0.has("deletedAt") ? nil : $0 }
    }

    /// Nothing to show until the client writes, unless a reply outlives a deleted note.
    public var visible: Bool { note != nil || reply != nil }
    public var noteText: String? { note?["text"].text }
    public var replyText: String { reply?["text"].text ?? "" }
    /// The note changed after the reply, or has none yet.
    public var waiting: Bool {
        guard let note, note["text"].hasNonblankText else { return false }
        guard let reply else { return true }
        return (reply["updatedAt"].number ?? 0) < (note["updatedAt"].number ?? 0)
    }
}

public enum NoteReplies {
    /// setNoteReply: trimmed and limited. Emptied, a live reply gets a
    /// deletion marker. The same text changes nothing.
    public static func write(_ text: String, exercise: RecordValue, week: Int, existing: RecordValue?,
                             at: Int64) -> RecordValue? {
        let trimmed = RecordKey(utf16: Array(JSNumber.webTrimmed(text).utf16.prefix(Limits.exerciseNote)))
        let live = existing.map { !$0.has("deletedAt") } ?? false
        if trimmed.units.isEmpty {
            guard live, var fields = existing?.fields else { return nil }
            fields["text"] = ""
            fields["deletedAt"] = .integer(at)
            fields["updatedAt"] = .integer(at)
            return .object(fields)
        }
        if live, existing?["text"].key == trimmed { return nil }
        let fields: RecordValue.Fields = [
            "id": .stringUnits(SlotID.noteReply(exercise.id, week: week)),
            "programId": exercise["programId"], "exerciseId": exercise["id"], "week": .integer(Int64(week)),
            "text": .stringUnits(trimmed),
            "createdAt": live ? existing?.fields?["createdAt"] ?? .integer(at) : .integer(at),
            "updatedAt": .integer(at),
        ]
        return .object(fields)
    }
}

/// The words of every destructive coaching confirmation, from the web
/// account screen. Each one names who keeps what.
public enum CoachingCopy {
    public static func leave(_ space: CoachingSpace) -> String {
        "leave \(space.counterpart)? you'll stop seeing their program here. they keep the program and the sets you've logged."
    }

    public static func remove(_ space: CoachingSpace) -> String {
        "remove \(space.name)? they lose access to this program. it stays here, with a new invite code."
    }

    public static func delete(_ space: CoachingSpace) -> String {
        "delete \(space.name)'s space? its programs and every logged set are deleted for both of you. this can't be undone."
    }

    public static func unsent(_ count: Int) -> String {
        "\(count) change\(count == 1 ? " hasn't" : "s haven't") synced yet. sync them before you go, or they're lost from this phone."
    }

    /// Added to the leave confirmation. These can't be sent, so waiting won't help.
    public static func refusedBeforeLeaving(_ count: Int) -> String {
        "the server refused \(count) change\(count == 1 ? "" : "s"), so your trainer never got \(count == 1 ? "it" : "them"). leaving deletes \(count == 1 ? "it" : "them") from this phone."
    }

    public static func bodyShare(_ space: CoachingSpace, on: Bool) -> String {
        on ? "sharing your body weight with \(space.counterpart)" : "stopped sharing your body weight with \(space.counterpart)"
    }

    /// Deleting a program with training (web ProgramSheet). In a client's
    /// space the trainer's overview loses it too.
    public static func programDeletionLocations(in space: CoachingSpace?) -> String {
        space?.isClientSpace == true ? "the calendar, progress and your overview of this client" : "the calendar and progress"
    }

    public static func deleteProgram(_ name: String, in space: CoachingSpace?) -> String {
        let place = programDeletionLocations(in: space)
        return "delete \(name)? its workouts and logged sets will disappear from \(place). to keep them, end the program instead."
    }

    public static func checkInShare(_ space: CoachingSpace, on: Bool) -> String {
        on ? "sharing your check-ins with \(space.counterpart)" : "stopped sharing your check-ins with \(space.counterpart)"
    }
}
