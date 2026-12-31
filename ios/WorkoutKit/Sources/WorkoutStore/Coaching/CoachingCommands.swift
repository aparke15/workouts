import Foundation
import WorkoutDomain

public enum CoachingStoreError: Error, Equatable {
    /// Coaching records belong to a signed-in account, never the anonymous namespace.
    case notSignedIn
    /// The validated role or space does not allow this here.
    case notAllowed
    /// The store shows another space or generation than the grant names.
    case wrongSpace
    case notFound
}

/// Coaching writes on the shown space. Each takes the space from a
/// validated grant and refuses when it is not the store's shown space or
/// its role does not allow the write. Pending marks and replication follow
/// the ordinary store path, so a reply or check-in survives offline and
/// syncs through the one coordinator.
extension StoreCommand {
    private func requireAccount() throws {
        guard case .account = space.owner else { throw CoachingStoreError.notSignedIn }
    }

    private func require(_ grant: CoachingSpace) throws {
        try requireAccount()
        guard grant.id.utf8.elementsEqual(space.id.utf8) else { throw CoachingStoreError.wrongSpace }
    }

    private func decoded(_ stored: StoredRecord?) throws -> RecordValue? {
        guard let stored else { return nil }
        return try RecordValue(json: Data(stored.payload.utf8))
    }

    // MARK: Check-ins (account records)

    public func checkIn(weekStart: String) throws -> RecordValue? {
        try requireAccount()
        guard let row = try decoded(record(.checkIns, id: SlotID.checkIn(weekStart))), !row.has("deletedAt"),
              RecordKind.checkIns.isValid(row) else { return nil }
        return row
    }

    /// Own live check-ins, newest week first.
    public func checkIns() throws -> [RecordValue] {
        try requireAccount()
        try checkReadable(.account)
        return try db.rows("""
            SELECT payload FROM records
            WHERE owner = ? AND record_set = 'account' AND kind = 'checkIns' AND deleted_at IS NULL
            """, [.text(space.owner.namespace)]) { row in
                guard let payload = row.text(0) else { throw StoreError.invalidRecord }
                return try RecordValue(json: Data(payload.utf8))
            }
            .filter { RecordKind.checkIns.isValid($0) }
            .sorted { ($0["weekStart"].text ?? "") > ($1["weekStart"].text ?? "") }
    }

    /// The client's own check-in. Only offered in a trainer's space, like the
    /// web card, but the record is the account's and stays when they leave.
    @discardableResult
    public func saveCheckIn(_ values: CheckInValues, weekStart: String, in grant: CoachingSpace,
                            at: Int64) throws -> Bool {
        try require(grant)
        guard grant.role == .client else { throw CoachingStoreError.notAllowed }
        let existing = try decoded(record(.checkIns, id: SlotID.checkIn(weekStart)))
        guard let row = CheckIns.write(values, weekStart: weekStart, existing: existing, at: at) else { return false }
        try write(.checkIns, row)
        return true
    }

    // MARK: Workout notes and replies (space records)

    public func noteThread(exercise: RecordKey, week: Int) throws -> NoteThread {
        let note = try decoded(record(.exerciseNotes, key: SlotID.exerciseNote(exercise, week: week)))
        let reply = try decoded(record(.noteReplies, key: SlotID.noteReply(exercise, week: week)))
        func belongs(_ row: RecordValue?) -> RecordValue? {
            guard let row, row["exerciseId"].key == exercise, row["week"].int == week else { return nil }
            return row
        }
        return NoteThread(week: week, note: belongs(note), reply: belongs(reply))
    }

    /// The trainer's reply in a client's space. Emptied, it is deleted.
    @discardableResult
    public func saveNoteReply(_ text: String, exercise id: RecordKey, week: Int, in grant: CoachingSpace,
                              at: Int64) throws -> Bool {
        try require(grant)
        guard CoachingPolicy.repliesInstead(in: grant), CoachingPolicy.mayWrite(.noteReplies, in: grant)
        else { throw CoachingStoreError.notAllowed }
        guard let exercise = try decoded(record(.exercises, key: id)), !exercise.has("deletedAt"),
              let program = exercise["programId"].key,
              let owner = try decoded(record(.programs, key: program)), !owner.has("deletedAt"),
              (1...max(1, owner["weeks"].int ?? 1)).contains(week)
        else { throw CoachingStoreError.notFound }
        let existing = try decoded(record(.noteReplies, key: SlotID.noteReply(id, week: week)))
        if let existing {
            guard existing["exerciseId"].key == id, existing["programId"].key == program,
                  existing["week"].int == week else { throw StoreError.invalidRecord }
        }
        guard let row = NoteReplies.write(text, exercise: exercise, week: week, existing: existing, at: at)
        else { return false }
        try write(.noteReplies, row)
        return true
    }

    // MARK: Assignment source

    /// A program of this space as copyProgram reads it: live days in order,
    /// live exercises and live plans. Only read, never changed.
    public func assignmentSource(_ id: RecordKey, in grant: CoachingSpace) throws -> AssignmentSource {
        try require(grant)
        guard grant.role == .trainer, id != SlotID.oneOffs,
              let program = try liveRows(.programs, program: id).first else { throw CoachingStoreError.notFound }
        let days = try liveRows(.days, program: id).sorted {
            let (a, b) = ($0["order"].number ?? 0, $1["order"].number ?? 0)
            return a != b ? a < b : $0.id < $1.id
        }
        return AssignmentSource(program: program, days: days, exercises: try liveRows(.exercises, program: id),
                                plans: try liveRows(.setPlans, program: id))
    }

    /// Programs a trainer can assign from the shown space: live, not the
    /// hidden one-off program, in name order.
    public func assignablePrograms(in grant: CoachingSpace) throws -> [(id: RecordKey, name: String)] {
        try require(grant)
        guard grant.role == .trainer else { return [] }
        try checkReadable()
        return try db.rows("""
            SELECT payload FROM records
            WHERE owner = ? AND space = ? AND kind = 'programs' AND deleted_at IS NULL
            """, space.bindings) { row in
                guard let payload = row.text(0) else { throw StoreError.invalidRecord }
                return try RecordValue(json: Data(payload.utf8))
            }
            .filter { RecordKind.programs.isValid($0) && $0.id != SlotID.oneOffs && $0["draft"] != true }
            .map { (id: $0.id, name: $0["name"].text ?? "") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Departure

    /// Edits in the shown space that still have to go up. Leaving waits for
    /// them. The account's own records stay on this phone, so they don't count.
    public func coachingUnsentCount() throws -> Int {
        try requireAccount()
        return Int(try db.integer("SELECT count(*) FROM records WHERE owner = ? AND space = ? AND pending IS NOT NULL",
                                  [.text(space.owner.namespace), .text(space.id)]))
    }

    /// Edits in the shown space the server refused. They exist only on this
    /// phone and can't be sent as they are, so leaving deletes them.
    public func coachingRefusedCount() throws -> Int {
        try requireAccount()
        return Int(try db.integer("""
            SELECT count(*) FROM records WHERE owner = ? AND space = ? AND refused IS NOT NULL AND pending IS NULL
            """, [.text(space.owner.namespace), .text(space.id)]))
    }
}
