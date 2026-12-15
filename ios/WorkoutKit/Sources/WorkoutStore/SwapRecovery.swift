import Foundation
import WorkoutDomain

extension StoreCommand {
    // Open sets can be non-contiguous. A count cannot identify the sets
    // that actually moved, or tell a swap deletion from another device's.
    func rememberSwap(_ plans: [RecordValue], from giver: RecordKey, to replacement: RecordKey,
                      program: RecordKey, week: Int, at: Int64) throws {
        guard case .account = space.owner else { return }
        for plan in plans {
            try db.execute("""
                INSERT INTO workout_swap_slots
                (owner, space, program_id, replacement, created_at, giver, week, plan_id, source)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, space.bindings + [program.binding, replacement.binding, .integer(at), giver.binding,
                                       .integer(Int64(week)), plan.id.binding,
                                       .text(String(decoding: try plan.jsonData(), as: UTF8.self))])
        }
    }

    func rememberSwapDeletion(_ plan: RecordValue) throws {
        guard case .account = space.owner, let program = plan["programId"].key else { return }
        try db.execute("""
            UPDATE workout_swap_slots AS s SET deletion = (
                SELECT payload FROM records p WHERE p.owner = s.owner AND p.space = s.space
                    AND p.kind = 'setPlans' AND p.program_id = s.program_id AND p.id = s.plan_id
                    AND p.deleted_at IS NOT NULL)
            WHERE owner = ? AND space = ? AND program_id = ? AND plan_id = ? AND deletion IS NULL
            """, space.bindings + [program.binding, plan.id.binding])
    }

    // A live server winner can sit above the giver's temporarily reduced
    // count. Only the explicit swap may delete it, never a later count diff.
    func movedSlots(_ program: RecordKey) throws -> Set<RecordKey> {
        guard case .account = space.owner else { return [] }
        let plans = try db.rows("""
            SELECT s.giver, typeof(s.giver), s.week, r.payload, g.payload, p.payload
            FROM workout_swap_slots s
            JOIN records r ON r.owner = s.owner AND r.space = s.space AND r.program_id = s.program_id
                AND r.kind = 'exercises' AND r.id = s.replacement AND r.deleted_at IS NULL
                AND json_extract(r.payload, '$.createdAt') = s.created_at
            JOIN records g ON g.owner = s.owner AND g.space = s.space AND g.program_id = s.program_id
                AND g.kind = 'exercises' AND g.id = s.giver AND g.deleted_at IS NULL
            JOIN records p ON p.owner = s.owner AND p.space = s.space AND p.program_id = s.program_id
                AND p.kind = 'setPlans' AND p.id = s.plan_id AND p.deleted_at IS NULL
            WHERE s.owner = ? AND s.space = ? AND s.program_id = ?
            """, space.bindings + [program.binding]) { row -> RecordKey? in
                let replacement = try RecordValue(json: row.blob(3))
                let giver = try RecordValue(json: row.blob(4))
                let plan = try RecordValue(json: row.blob(5))
                let week = Int(row.integer(2))
                guard plan["exerciseId"].key == (try row.recordKey()), plan["week"].int == week,
                      replacement["dayId"] == giver["dayId"],
                      replacement["swapOf"].key == (giver["swapOf"].key ?? giver.id),
                      replacement["activeFromWeek"].int == week, replacement["activeUntilWeek"].int == week
                else { return nil }
                return plan.id
            }
        return Set(plans.compactMap { $0 })
    }

    // Return a known slot before asking the planner for missing sets.
    // Never replace a different tombstone, an archived reference, or an
    // incoming live goal with a freshly stamped copy of the old goal.
    func returnMovedSlots(_ replacement: RecordValue, to giver: RecordKey, program: RecordKey,
                          week: Int, _ stamp: TrainingWrite) throws -> Bool {
        guard case .account = space.owner, let created = replacement["createdAt"].int else { return false }
        let slots = try db.rows("""
            SELECT source, deletion FROM workout_swap_slots
            WHERE owner = ? AND space = ? AND program_id = ? AND replacement = ?
                AND created_at = ? AND giver = ? AND week = ?
            """, space.bindings + [program.binding, replacement.id.binding, .integer(Int64(created)),
                                   giver.binding, .integer(Int64(week))]) { row in
                (try RecordValue(json: row.blob(0)), row.text(1))
            }
        guard !slots.isEmpty else { return false }
        if loading?.staged == true { try scheduleRegeneration(program) }
        let deferred = try deferRegeneration(program, editingWeek: week)
        let logged = try liveLogPlanIDs()
        for (source, removed) in slots {
            let current = try record(.setPlans, key: source.id).map { try RecordValue(json: Data($0.payload.utf8)) }
            let incoming = try stagedRow(.setPlans, id: source.id)
            let deletion = try removed.map { try RecordValue(json: Data($0.utf8)) }
            // A queued swap may only have hidden the original, and a
            // server edit may already have replaced our deletion.
            if let current, !current.has("deletedAt"), sameSlot(current, source) { continue }
            guard var fields = source.fields else { throw StoreError.invalidRecord }
            let reusable = deletion != nil && current == deletion && !logged.contains(source.id)
                && (incoming == nil || incoming == deletion || incoming.map { sameSlot($0, source) } == true)
            fields["updatedAt"] = stamp.time
            let row = reusable ? RecordValue.object(fields) : stamp.newRow(fields)
            if !reusable {
                guard try record(.setPlans, key: row.id) == nil,
                      try stagedRow(.setPlans, id: row.id) == nil else { throw StoreError.invalidRecord }
            }
            if deferred {
                try holdReturnedPlan(row, program: program, deletion: reusable ? removed : nil)
            } else {
                try write(.setPlans, row)
            }
        }
        return true
    }

    private func sameSlot(_ candidate: RecordValue, _ source: RecordValue) -> Bool {
        !candidate.has("deletedAt") && candidate["programId"] == source["programId"]
            && candidate["exerciseId"] == source["exerciseId"] && candidate["week"] == source["week"]
            && candidate["setNumber"] == source["setNumber"]
    }

    // Called only for clean drafts. The acknowledged swap deletion can
    // arrive on a later page after give-back and logging. It is the exact
    // predecessor of the draft, not a competing delete.
    package func replaysSwapDeletion(_ data: RecordValue, local: StoredRecord) throws -> Bool {
        guard data.has("deletedAt"), let program = data["programId"].key,
              let prior = try db.first("""
                SELECT deletion FROM sync_returned_plans WHERE owner = ? AND space = ?
                    AND program_id = ? AND plan_id = ? AND draft = ? AND deletion IS NOT NULL
                """, space.bindings + [program.binding, data.id.binding, .text(local.payload)],
                                         read: { $0.blob(0) }) else { return false }
        return try RecordValue(json: prior) == data
    }

    // Until a pull identifies the plan, the new log must not escape with
    // a reference we may have to change. No previously synced log is moved.
    func rememberReturnedLog(_ log: RecordValue) throws {
        guard case .account = space.owner, let plan = log["setPlanId"].key,
              let program = log["programId"].key else { return }
        try db.execute("""
            UPDATE sync_returned_plans SET local_log = ?
            WHERE owner = ? AND space = ? AND program_id = ? AND plan_id = ?
            """, [.text(String(decoding: try log.jsonData(), as: UTF8.self))] + space.bindings
                  + [program.binding, plan.binding])
    }

    package func waitingForReturnedPlan(_ log: RecordValue) throws -> Bool {
        guard let program = log["programId"].key, let plan = log["setPlanId"].key,
              let saved = try db.first("""
                SELECT local_log FROM sync_returned_plans WHERE owner = ? AND space = ?
                    AND program_id = ? AND plan_id = ? AND local_log IS NOT NULL
                """, space.bindings + [program.binding, plan.binding], read: { $0.blob(0) }) else { return false }
        return try RecordValue(json: saved) == log
    }

    // A different deletion supersedes the original slot. Fulfil the
    // local give-back at a separate ID, preserving the remote tombstone
    // and only redirecting the exact unsent log created on this draft.
    func separateSupersededReturns(_ program: RecordKey, _ stamp: TrainingWrite) throws {
        let rows = try db.rows("""
            SELECT d.draft, d.local_log, p.payload FROM sync_returned_plans d
            JOIN records p ON p.owner = d.owner AND p.space = d.space AND p.kind = 'setPlans' AND p.id = d.plan_id
            WHERE d.owner = ? AND d.space = ? AND d.program_id = ?
                AND p.pending IS NULL AND p.refused IS NULL AND p.payload <> d.draft
            """, space.bindings + [program.binding]) { row -> (RecordValue, String?)? in
                let draft = try RecordValue(json: row.blob(0))
                let current = try RecordValue(json: row.blob(2))
                return sameSlot(current, draft) ? nil : (draft, row.text(1))
            }.compactMap { $0 }
        guard !rows.isEmpty else { return }
        let progress = try trainingProgram(program).progress
        for (draft, saved) in rows {
            try Task.checkCancellation()
            guard let ex = progress.exercises.first(where: { $0["id"] == draft["exerciseId"] }),
                  let week = draft["week"].int, ex.setCount(week: week) > 0, let fields = draft.fields else { continue }
            let same = progress.plans.first {
                $0["exerciseId"] == draft["exerciseId"] && $0["week"] == draft["week"]
                    && $0["setNumber"] == draft["setNumber"]
            }
            let target: RecordKey
            if let same {
                guard !progress.logs.contains(where: { $0["setPlanId"] == same["id"] }) else { continue }
                target = same.id
            } else {
                let fresh = stamp.newRow(fields)
                try insert(.setPlans, fresh)
                target = fresh.id
            }
            guard let saved else { continue }
            let log = try RecordValue(json: Data(saved.utf8))
            guard let current = try record(.setLogs, key: log.id), current.pending != nil,
                  try RecordValue(json: Data(current.payload.utf8)) == log, var fields = log.fields else { continue }
            fields["setPlanId"] = .stringUnits(target)
            try write(.setLogs, .object(fields))
        }
    }
}
