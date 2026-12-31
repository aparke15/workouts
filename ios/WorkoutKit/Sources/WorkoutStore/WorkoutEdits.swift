import Foundation
import WorkoutDomain

extension StoreCommand {
    func checkedSession(_ target: WorkoutTarget, allowPaused: Bool = false) throws -> WorkoutSession {
        guard target.space == space else { throw StoreError.wrongSpace }
        guard let current = try session(), current.revision == target.revision,
              allowPaused || current.pausedAt == nil else { throw StoreError.invalidRecord }
        return current
    }

    func workoutProgram(_ session: WorkoutSession) throws -> TrainingProgram {
        let id = RecordKey(session.programId)
        let full = try trainingProgram(id)
        guard try canRegenerate(id),
              full.progress.days.contains(where: { $0.id == RecordKey(session.dayId) })
        else { throw StoreError.invalidRecord }
        return full
    }

    // A saved undo contains pre-edit plans. Never replay those across a structure change.
    // Rest belongs to the last logged set and keeps its original deadline.
    func changedStructure(_ session: WorkoutSession, _ stamp: TrainingWrite, focus: RecordKey? = nil,
                          creatingFor exercise: RecordKey? = nil, givingBack: Bool = false) throws {
        try regenerate(RecordKey(session.programId), stamp, editingWeek: session.week,
                       creatingFor: exercise.map { [$0] } ?? [], givingBack: givingBack)
        try removeUndo(session.undoSequence)
        var updated = session
        updated.undoSequence = nil
        updated.nextExerciseId = focus?.string
        if let saved = updated.interval, try !saved.matches(updated.day(in: workoutProgram(updated))) {
            updated.interval = nil
        }
        updated.revision = version
        try setActiveSession(JSONEncoder().encode(updated))
    }

    /// Grow this week only. Focus the actual generated slot, which can
    /// have a fresh ID when the deterministic ID has archived history.
    public func appendDrop(_ target: WorkoutTarget, exercise: RecordValue, _ stamp: TrainingWrite) throws {
        var session = try checkedSetSession(target)
        let day = try session.day(in: workoutProgram(session))
        try target.checkAppend(exercise, in: day)
        guard session.interval == nil, day.exercises.contains(exercise),
              let nextNumber = day.nextDropSetNumber(for: exercise)
        else { throw WorkoutInputError.staleSet }
        let week = session.week, count = exercise.setCount(week: week) + 1
        try revise(.exercises, exercise, stamp.draftEdit) {
            $0["weekSetCounts"] = Swaps.withWeekCount(exercise, week: week, count: count)
        }
        try regenerate(RecordKey(session.programId), stamp.draftEdit, editingWeek: week,
                       creatingFor: [exercise.id], protectForeignSlots: true)
        session.nextExerciseId = try exercise.id.requireString()
        guard let slot = try session.day(in: workoutProgram(session)).next,
              slot["exerciseId"] == exercise["id"], slot["setNumber"].int == nextNumber,
              !day.plans.contains(where: { $0.id == slot.id }) else { throw WorkoutInputError.staleSet }
        try removeUndo(session.undoSequence)
        session.undoSequence = nil
        session.rest = nil
        session.revision = version
        session.addedDrops = (session.addedDrops ?? []) + [.init(slot)]
        try setActiveSession(JSONEncoder().encode(session))
    }

    @discardableResult
    public func quickSwap(_ target: WorkoutTarget, exercise: RecordKey, name: String,
                          startWeight: Double?, _ stamp: TrainingWrite) throws -> RecordKey {
        let session = try checkedSession(target)
        let full = try workoutProgram(session)
        let week = session.week
        let day = full.day(RecordKey(session.dayId), week: week)
        guard week >= full.progress.currentWeek,
              let ex = day.exercises.first(where: { $0.id == exercise }),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoreError.invalidRecord }
        try target.checkMetric(ex)
        guard let metric = ex.phoneMetric, metric != .interval, metric == .weighted || startWeight == nil
        else { throw WorkoutInputError.unsupportedMetric }
        let sets = day.plans.filter { $0["exerciseId"].key == exercise }
        let open = sets.filter { day.logs[$0.id] == nil }
        guard !open.isEmpty else { throw StoreError.invalidRecord }
        if ex.has("swapOf"), !full.progress.logs.contains(where: { $0["exerciseId"].key == exercise }) {
            try renameExercise(ex, name: name, startWeight: startWeight, stamp)
            try changedStructure(session, stamp, focus: exercise)
            return exercise
        }
        let draft = try Swaps.today(ex, week: week, open: open.count, name: name, startWeight: startWeight)
        guard let fields = draft.fields else { throw StoreError.invalidRecord }
        let replacement = stamp.newRow(fields)
        try insert(.exercises, replacement)
        try revise(.exercises, ex, stamp) {
            $0["weekSetCounts"] = Swaps.withWeekCount(ex, week: week, count: sets.count - open.count)
        }
        try rememberSwap(open, from: exercise, to: replacement.id, program: full.program.id, week: week, at: stamp.at)
        if try deferRegeneration(full.program.id, editingWeek: week) {
            for plan in open {
                try db.execute("""
                    INSERT INTO sync_swapped_plans VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, space.bindings + [full.program.id.binding, replacement.id.binding, plan.id.binding,
                                           exercise.binding, .integer(Int64(week)),
                                           .text(String(decoding: try plan.jsonData(), as: UTF8.self))])
            }
        } else {
            for plan in open { try tombstone(.setPlans, plan, stamp) }
        }
        try changedStructure(session, stamp, focus: replacement.id, creatingFor: replacement.id)
        return replacement.id
    }

    /// Permanent changes are for the planned exercise, never a one-week replacement.
    @discardableResult
    public func swap(_ target: WorkoutTarget, exercise: RecordKey, name: String,
                     startWeight: Double?, _ stamp: TrainingWrite) throws -> RecordKey {
        let session = try checkedSession(target)
        let full = try workoutProgram(session)
        guard let ex = full.day(RecordKey(session.dayId), week: session.week).exercises.first(where: {
            $0.id == exercise
        }), !ex.has("swapOf"), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw StoreError.invalidRecord }
        try target.checkMetric(ex)
        guard let metric = ex.phoneMetric, metric == .weighted || startWeight == nil
        else { throw WorkoutInputError.unsupportedMetric }
        let logs = full.progress.logs.filter { $0["exerciseId"].key == exercise }
        if logs.isEmpty {
            try renameExercise(ex, name: name, startWeight: startWeight, stamp)
            try changedStructure(session, stamp)
            return exercise
        }
        let current = full.progress.currentWeek
        let logged = logs.contains { $0["week"].int == current }
        let from = max(ex["activeFromWeek"].int ?? 1, current + (logged ? 1 : 0))
        guard from <= full.progress.weeks,
              var fields = Swaps.differentExercise(ex, name: name, startWeight: startWeight).fields
        else { throw StoreError.invalidRecord }
        fields["activeFromWeek"] = .integer(Int64(from))
        fields["replacedById"] = nil
        let replacement = stamp.newRow(fields)
        try insert(.exercises, replacement)
        try revise(.exercises, ex, stamp) {
            $0["activeUntilWeek"] = .integer(Int64(from - 1))
            $0["replacedById"] = replacement["id"]
        }
        try changedStructure(session, stamp, creatingFor: replacement.id)
        return replacement.id
    }

    public func setWorkoutNote(_ target: WorkoutTarget, exercise: RecordKey, text: String,
                               _ stamp: TrainingWrite) throws {
        try checkMayWriteNotes()
        var session = try checkedSession(target)
        let full = try workoutProgram(session)
        guard let ex = full.day(RecordKey(session.dayId), week: session.week).exercises.first(where: {
            $0.id == exercise
        }) else { throw StoreError.invalidRecord }
        let id = SlotID.exerciseNote(exercise, week: session.week)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let stored = try record(.exerciseNotes, id: id.requireString()), stored.deletedAt == nil {
            let note = try RecordValue(json: Data(stored.payload.utf8))
            guard note["programId"] == ex["programId"], note["exerciseId"] == ex["id"],
                  note["week"].int == session.week else { throw StoreError.invalidRecord }
            if note["text"] == .string(trimmed) { return }
            try revise(.exerciseNotes, note, stamp) {
                $0["text"] = .string(trimmed)
                if trimmed.isEmpty { $0["deletedAt"] = stamp.time }
            }
        } else {
            if trimmed.isEmpty { return }
            try write(.exerciseNotes, stamp.newRow([
                "programId": ex["programId"], "exerciseId": ex["id"],
                "week": .integer(Int64(session.week)), "text": .string(trimmed),
            ], id: id))
        }
        session.revision = version
        try setActiveSession(JSONEncoder().encode(session))
    }

    private func renameExercise(_ ex: RecordValue, name: String, startWeight: Double?, _ stamp: TrainingWrite) throws {
        let changed = Swaps.differentExercise(ex, name: name, startWeight: startWeight)
        try revise(.exercises, changed, stamp) { _ in }
    }

    private func tombstone(_ kind: RecordKind, _ row: RecordValue, _ stamp: TrainingWrite) throws {
        try revise(kind, row, stamp) { $0["deletedAt"] = stamp.time }
        if kind == .setPlans { try rememberSwapDeletion(row) }
    }

    // Read the giver's current count each time. A chain must pass the accumulated
    // count on to the preceding replacement before any of them are deleted.
    private func giveBack(_ replacement: RecordValue, in day: inout [RecordValue],
                          _ stamp: TrainingWrite) throws -> RecordKey? {
        guard let giver = Swaps.giver(of: replacement, in: day),
              let index = day.firstIndex(of: giver), var fields = giver.fields else { return nil }
        fields["weekSetCounts"] = Swaps.countsGivenBack(to: giver, from: replacement)
        fields["updatedAt"] = stamp.version(after: giver["updatedAt"])
        day[index] = .object(fields)
        try write(.exercises, day[index])
        return giver.id
    }

    @discardableResult
    public func unswap(_ target: WorkoutTarget, replacement: RecordKey, _ stamp: TrainingWrite) throws -> RecordKey? {
        let session = try checkedSession(target)
        let full = try workoutProgram(session)
        var day = full.progress.exercises.filter { $0["dayId"].key == RecordKey(session.dayId) }
        guard let ex = day.first(where: { $0.id == replacement }), ex.has("swapOf"),
              ex["activeFromWeek"].int == session.week, ex["activeUntilWeek"].int == session.week,
              !full.progress.logs.contains(where: { $0["exerciseId"].key == replacement })
        else { throw StoreError.invalidRecord }
        try session.day(in: full).requirePhoneLogging()
        try target.checkMetric(ex)
        if let original = Swaps.giver(of: ex, in: day) {
            try target.checkMetric(original)
            guard let metric = ex.phoneMetric, original.phoneMetric == metric else {
                throw WorkoutInputError.unsupportedMetric
            }
        }
        let giver = try giveBack(ex, in: &day, stamp)
        let returned = try giver.map {
            try returnMovedSlots(ex, to: $0, program: full.program.id, week: session.week, stamp)
        } ?? []
        try tombstone(.exercises, ex, stamp)
        try changedStructure(session, stamp, focus: giver, creatingFor: returned.isEmpty ? giver : nil,
                             givingBack: returned.isEmpty)
        // Regeneration can dirty a previously acknowledged goal. Bind the
        // next log to the plan's final state in this same transaction.
        for key in returned {
            if let plan = try record(.setPlans, key: key), plan.deletedAt == nil,
               plan.pending != nil || plan.refused != nil {
                try observeReturnedPlan(key, program: full.program.id)
            }
        }
        return giver
    }

    public func discardWorkout(_ target: WorkoutTarget, _ stamp: TrainingWrite) throws {
        let session = try checkedSession(target, allowPaused: true)
        let id = RecordKey(session.programId)
        let day = RecordKey(session.dayId)
        let wholeDay = id == SlotID.oneOffs
        let full = try workoutProgram(session)
        guard let row = full.progress.days.first(where: { $0.id == day }) else { throw StoreError.invalidRecord }
        let all = try programRows(.exercises, program: id, includeDeleted: true).filter { $0["dayId"].key == day }
        let ids = Set(all.map(\.id))
        var live = all.filter { !$0.has("deletedAt") }
        func added(_ item: RecordValue) -> Bool {
            guard let created = item["createdAt"].int else { return false }
            return created >= session.startedAt
        }
        let remove = live.indices.filter { i in
            wholeDay || (live[i]["activeFromWeek"].int == session.week
                && live[i]["activeUntilWeek"].int == session.week && added(live[i]))
        }
        if !wholeDay {
            let newest = remove.sorted { (live[$0]["order"].number ?? 0) > (live[$1]["order"].number ?? 0) }
            for i in newest where live[i].has("swapOf") {
                _ = try giveBack(live[i], in: &live, stamp)
            }
        }
        for i in remove { try tombstone(.exercises, live[i], stamp) }
        if wholeDay {
            if let incoming = try stagedRow(.days, id: day), incoming["programId"].key != SlotID.oneOffs {
                // The user discarded the local one-off. Relinquish only
                // its own day row. The staged deletion or foreign day
                // must survive unchanged, with no outgoing day tombstone.
                try db.execute("""
                    DELETE FROM records WHERE owner = ? AND space = ? AND kind = 'days'
                        AND id = ? AND program_id = ?
                    """, space.bindings + [day.binding, SlotID.oneOffs.binding])
            } else {
                try tombstone(.days, row, stamp)
            }
        }
        // A client can write a note while their trainer logs for them. It stays theirs.
        for kind in trainsClient ? [RecordKind.setLogs] : [.setLogs, .exerciseNotes] {
            for item in try liveRows(kind, program: id)
            where item["week"].int == session.week && ids.contains(item["exerciseId"].key ?? "") && added(item) {
                try tombstone(kind, item, stamp)
            }
        }
        try regenerate(id, stamp, editingWeek: session.week)
        try removeUndo(session.undoSequence)
        try setActiveSession(nil)
    }
}

extension StoreCommand {
    // A swap during reconciliation must not publish a delete followed
    // by a newer recreation on give-back. Only a live replacement hides
    // the original open plans. Discard or unswap exposes them unchanged.
    func swappedPlans(_ program: RecordKey) throws -> Set<RecordKey> {
        let rows = try db.rows("""
            SELECT s.giver, typeof(s.giver), s.week, p.payload, r.payload, s.source, g.payload
            FROM sync_swapped_plans s
            JOIN records g ON g.owner = s.owner AND g.space = s.space
                AND g.program_id = s.program_id AND g.kind = 'exercises'
                AND g.id = s.giver AND g.deleted_at IS NULL
            JOIN records r ON r.owner = s.owner AND r.space = s.space
                AND r.program_id = s.program_id AND r.kind = 'exercises'
                AND r.id = s.replacement AND r.deleted_at IS NULL
            JOIN records p ON p.owner = s.owner AND p.space = s.space
                AND p.program_id = s.program_id AND p.kind = 'setPlans'
                AND p.id = s.plan_id AND p.deleted_at IS NULL
            WHERE s.owner = ? AND s.space = ? AND s.program_id = ?
            """, space.bindings + [program.binding]) { row -> RecordKey? in
                let plan = try RecordValue(json: row.blob(3))
                let replacement = try RecordValue(json: row.blob(4))
                let week = Int(row.integer(2))
                let giver = try RecordValue(json: row.blob(6))
                guard try RecordValue(json: row.blob(5)) == plan,
                      replacement["dayId"] == giver["dayId"],
                      replacement["swapOf"].key == (giver["swapOf"].key ?? giver.id),
                      plan["exerciseId"].key == (try row.recordKey()), plan["week"].int == week,
                      replacement.has("swapOf"), replacement["activeFromWeek"].int == week,
                      replacement["activeUntilWeek"].int == week else { return nil }
                return plan.id
            }
        return Set(rows.compactMap { $0 })
    }

    func settleSwaps(_ program: RecordKey, _ stamp: TrainingWrite, loggedSlots: inout Set<RecordKey>?) throws {
        let hidden = try swappedPlans(program)
        if !hidden.isEmpty, loggedSlots == nil { loggedSlots = try liveLogPlanIDs() }
        for key in hidden.sorted() where loggedSlots?.contains(key) != true {
            guard let row = try record(.setPlans, key: key), row.deletedAt == nil else { continue }
            let plan = try RecordValue(json: Data(row.payload.utf8))
            guard plan["programId"].key == program else { continue }
            try tombstone(.setPlans, plan, stamp)
        }
        try db.execute("""
            DELETE FROM sync_swapped_plans AS s WHERE owner = ? AND space = ? AND program_id = ?
                AND NOT EXISTS (
                    SELECT 1 FROM records p WHERE p.owner = s.owner AND p.space = s.space
                        AND p.program_id = s.program_id AND p.kind = 'setPlans' AND p.id = s.plan_id
                        AND p.pending IS NOT NULL AND p.deleted_at IS NOT NULL
                )
            """, space.bindings + [program.binding])
    }
}

extension StoreCommand {
    // Keep the draft in records so the workout, its logs and undo all
    // address the same ID. A clean draft yields to the normal pull merge
    // regardless of the give-back clock. Explicit edits use normal pending
    // marks. Only an unchanged draft needs a push after reconciliation.
    func holdReturnedPlan(_ row: RecordValue, program: RecordKey, deletion: String? = nil) throws {
        try write(.setPlans, row)
        try db.execute("""
            UPDATE records SET pending = NULL
            WHERE owner = ? AND space = ? AND kind = 'setPlans' AND id = ? AND pending = ?
            """, space.bindings + [row.id.binding, .integer(version)])
        try db.execute("""
            INSERT OR REPLACE INTO sync_returned_plans(owner, space, program_id, plan_id, draft, deletion, promote)
            SELECT owner, space, program_id, id, payload, ?, 1 FROM records
            WHERE owner = ? AND space = ? AND program_id = ? AND kind = 'setPlans' AND id = ?
            """, [deletion.map(Value.text) ?? .null] + space.bindings + [program.binding, row.id.binding])
    }
}
