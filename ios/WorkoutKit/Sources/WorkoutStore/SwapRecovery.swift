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
                          week: Int, _ stamp: TrainingWrite) throws -> [RecordKey] {
        guard case .account = space.owner, let created = replacement["createdAt"].int else { return [] }
        let slots = try db.rows("""
            SELECT source, deletion FROM workout_swap_slots
            WHERE owner = ? AND space = ? AND program_id = ? AND replacement = ?
                AND created_at = ? AND giver = ? AND week = ?
            """, space.bindings + [program.binding, replacement.id.binding, .integer(Int64(created)),
                                   giver.binding, .integer(Int64(week))]) { row in
                (try RecordValue(json: row.blob(0)), row.text(1))
            }
        guard !slots.isEmpty else { return [] }
        var returned = [RecordKey]()
        if loading?.staged == true { try scheduleRegeneration(program) }
        let deferred = try deferRegeneration(program, editingWeek: week)
        let logged = try liveLogPlanIDs()
        for (source, removed) in slots {
            let stored = try record(.setPlans, key: source.id)
            let current = try stored.map { try RecordValue(json: Data($0.payload.utf8)) }
            let incoming = try stagedRow(.setPlans, id: source.id)
            let deletion = try removed.map { try RecordValue(json: Data($0.utf8)) }
            // A queued swap may only have hidden the original, and a
            // server edit may already have replaced our deletion.
            if let current, sameSlot(current, source) {
                if deferred { try observeReturnedPlan(source.id, program: program) }
                returned.append(source.id)
                continue
            }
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
            returned.append(row.id)
        }
        return returned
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
        // A refusal with no dependent log already retired the draft.
        // A set logged later still needs a live server plan.
        if try record(.setPlans, key: plan)?.refused != nil {
            try observeReturnedPlan(plan, program: program)
        }
        try db.execute("""
            UPDATE sync_returned_plans SET local_log = ?
            WHERE owner = ? AND space = ? AND program_id = ? AND plan_id = ?
            """, [.text(String(decoding: try log.jsonData(), as: UTF8.self))] + space.bindings
                  + [program.binding, plan.binding])
    }

    // A local correction can update the exact held set in place. Do
    // this in the edit transaction, never by trusting a mismatch later
    // during reconciliation. A move, replacement or synced log is not
    // evidence that the newly stored set has never left this device.
    func updateHeldLog(previous: String, edited: String) throws {
        guard case .account = space.owner else { return }
        let old = try RecordValue(json: Data(previous.utf8))
        guard let program = old["programId"].key, let plan = old["setPlanId"].key else { return }
        let key = space.bindings + [program.binding, plan.binding]
        guard let saved = try db.first("""
            SELECT local_log FROM sync_returned_plans
            WHERE owner = ? AND space = ? AND program_id = ? AND plan_id = ? AND local_log IS NOT NULL
            """, key, read: { $0.blob(0) }), try RecordValue(json: saved) == old else { return }
        let next = try RecordValue(json: Data(edited.utf8))
        let identity = ["id", "createdAt", "programId", "exerciseId", "week", "setPlanId"]
        guard identity.allSatisfy({ old[$0] == next[$0] }) else { return }
        try db.execute("""
            UPDATE sync_returned_plans SET local_log = ?
            WHERE owner = ? AND space = ? AND program_id = ? AND plan_id = ?
            """, [.text(edited)] + key)
    }

    package func waitingForReturnedPlan(_ log: RecordValue) throws -> Bool {
        guard let program = log["programId"].key, let plan = log["setPlanId"].key,
              let saved = try db.first("""
                SELECT local_log FROM sync_returned_plans WHERE owner = ? AND space = ?
                    AND program_id = ? AND plan_id = ? AND local_log IS NOT NULL
                """, space.bindings + [program.binding, plan.binding], read: { $0.blob(0) }) else { return false }
        return try !log.has("deletedAt") && RecordValue(json: saved).id == log.id
    }

    // Live slots hidden by a queued swap need a dependency too, but
    // must retain their current payload, pending version and refusal.
    func observeReturnedPlan(_ plan: RecordKey, program: RecordKey) throws {
        try db.execute("""
            INSERT OR IGNORE INTO sync_returned_plans(owner, space, program_id, plan_id, draft, promote)
            SELECT owner, space, program_id, id, payload, 0 FROM records
            WHERE owner = ? AND space = ? AND program_id = ? AND kind = 'setPlans' AND id = ?
            """, space.bindings + [program.binding, plan.binding])
    }

    // Restore a local view of the completed set across a pull failure
    // after a winner or a permission reset. Never publish this projection.
    func includeUnresolvedReturns(_ program: RecordKey, plans: inout [RecordValue], logs: [RecordValue]) throws {
        guard case .account = space.owner, !logs.isEmpty else { return }
        let drafts = try db.rows("""
            SELECT draft, local_log FROM sync_returned_plans WHERE owner = ? AND space = ?
                AND program_id = ? AND local_log IS NOT NULL
            """, space.bindings + [program.binding]) { (try RecordValue(json: $0.blob(0)), try RecordValue(json: $0.blob(1))) }
        for (draft, log) in drafts where logs.contains(log) && !plans.contains(where: { $0.id == draft.id }) {
            plans.append(draft)
        }
        if !drafts.isEmpty { plans.sort { $0.id < $1.id } }
    }

    // A clean, unchanged draft becomes a push candidate. Observed slots
    // already have their own sync state. Do not detach a log just because
    // the push is now possible. A refusal also cannot authorize its log.
    func settleReturnedPlans(_ program: RecordKey) throws {
        let scope = space.bindings + [program.binding]
        let rows = try db.rows("""
            SELECT draft, promote, local_log FROM sync_returned_plans
            WHERE owner = ? AND space = ? AND program_id = ?
            """, scope) { (try RecordValue(json: $0.blob(0)), $0.integer(1) != 0, $0.text(2)) }
        for (draft, promote, log) in rows {
            let key = scope + [draft.id.binding]
            guard let stored = try record(.setPlans, key: draft.id) else { continue }
            let plan = try RecordValue(json: Data(stored.payload.utf8))
            guard sameSlot(plan, draft) else { continue }
            if promote && stored.pending == nil && stored.refused == nil && plan == draft {
                try db.execute("""
                    UPDATE records SET pending = ? WHERE owner = ? AND space = ? AND program_id = ?
                        AND kind = 'setPlans' AND id = ?
                    """, [.integer(version)] + key)
            } else if stored.pending == nil {
                if stored.refused == nil || log == nil {
                    try db.execute("""
                        DELETE FROM sync_returned_plans
                        WHERE owner = ? AND space = ? AND program_id = ? AND plan_id = ?
                        """, key)
                }
                continue
            }
            try db.execute("""
                UPDATE sync_returned_plans SET promote = 0, draft = ?, deletion = NULL
                WHERE owner = ? AND space = ? AND program_id = ? AND plan_id = ?
                """, [.text(stored.payload)] + key)
        }
    }

    func decideReturnedPlan(_ key: RecordKey, refused: Bool) throws {
        let values = space.bindings + [key.binding]
        let drafts = try db.rows("""
            SELECT rowid, draft, local_log FROM sync_returned_plans WHERE owner = ? AND space = ? AND plan_id = ?
            """, values) { ($0.integer(0), try RecordValue(json: $0.blob(1)), $0.text(2)) }
        guard !drafts.isEmpty, let stored = try record(.setPlans, key: key) else { return }
        let plan = try RecordValue(json: Data(stored.payload.utf8))
        for (id, draft, log) in drafts {
            guard sameSlot(plan, draft), !refused || log == nil else { continue }
            try db.execute("DELETE FROM sync_returned_plans WHERE rowid = ?", [.integer(id)])
        }
    }

    // A different deletion supersedes the original slot. The fresh slot
    // and its unsent log share a dependency until that new slot settles.
    func separateSupersededReturns(_ program: RecordKey, _ stamp: TrainingWrite) throws {
        let rows = try db.rows("""
            SELECT d.draft, d.local_log, p.payload FROM sync_returned_plans d
            LEFT JOIN records p ON p.owner = d.owner AND p.space = d.space AND p.kind = 'setPlans' AND p.id = d.plan_id
            WHERE d.owner = ? AND d.space = ? AND d.program_id = ?
                AND p.pending IS NULL AND p.refused IS NULL AND (p.payload IS NULL OR p.payload <> d.draft)
            """, space.bindings + [program.binding]) { row -> (RecordValue, String?)? in
                let draft = try RecordValue(json: row.blob(0))
                if let payload = row.text(2), try sameSlot(RecordValue(json: Data(payload.utf8)), draft) { return nil }
                return (draft, row.text(1))
            }.compactMap { $0 }
        guard !rows.isEmpty else { return }
        let progress = try trainingProgram(program, projectingReturns: false).progress
        // A slot can have a live reference outside this program's visible
        // history. Reserve all such keys plus targets already awaiting a
        // decision. Each claim below also reserves its target immediately.
        var unavailable = try liveLogPlanIDs()
        unavailable.formUnion(try db.rows("""
            SELECT plan_id, typeof(plan_id) FROM sync_returned_plans WHERE owner = ? AND space = ?
            UNION ALL
            SELECT id, typeof(id) FROM records WHERE owner = ? AND space = ?
                AND kind = 'setPlans' AND refused IS NOT NULL
            """, space.bindings + space.bindings) { try $0.recordKey() })
        for (draft, saved) in rows.sorted(by: { $0.0.id < $1.0.id }) {
            try Task.checkCancellation()
            guard let ex = progress.exercises.first(where: { $0["id"] == draft["exerciseId"] }),
                  let week = draft["week"].int, ex.setCount(week: week) > 0, let fields = draft.fields else { continue }
            var unsent: RecordValue?
            if let saved {
                let log = try RecordValue(json: Data(saved.utf8))
                if let current = try record(.setLogs, key: log.id), current.pending != nil {
                    let data = try RecordValue(json: Data(current.payload.utf8))
                    if data == log { unsent = log }
                    else if !data.has("deletedAt") && data["setPlanId"] == draft["id"] {
                        // Leave the page and queue intact if the saved
                        // dependency no longer proves this is our log.
                        throw ReplicationError.invalidated
                    }
                }
            }
            let matching = progress.plans.filter { sameSlot($0, draft) }
            let target: RecordValue
            if let open = matching.first(where: { !unavailable.contains($0.id) }) {
                target = open
            } else if unsent == nil && !matching.isEmpty {
                // History already fulfils the slot and there is no longer
                // an independent local set to save.
                try db.execute("""
                    DELETE FROM sync_returned_plans
                    WHERE owner = ? AND space = ? AND program_id = ? AND plan_id = ?
                    """, space.bindings + [program.binding, draft.id.binding])
                continue
            } else {
                var fresh: RecordValue?
                for _ in 0..<8 {
                    let candidate = stamp.newRow(fields)
                    guard !unavailable.contains(candidate.id),
                          try record(.setPlans, key: candidate.id) == nil else { continue }
                    fresh = candidate
                    break
                }
                guard let fresh else { throw StoreError.invalidRecord }
                try insert(.setPlans, fresh)
                target = fresh
            }
            unavailable.insert(target.id)
            var redirected = Value.null
            if var fields = unsent?.fields {
                fields["setPlanId"] = target["id"]
                let local = RecordValue.object(fields)
                try write(.setLogs, local)
                redirected = .text(String(decoding: try local.jsonData(), as: UTF8.self))
            }
            try db.execute("""
                UPDATE sync_returned_plans SET plan_id = ?, draft = ?, local_log = ?, promote = 0, deletion = NULL
                WHERE owner = ? AND space = ? AND program_id = ? AND plan_id = ?
                """, [target.id.binding, .text(String(decoding: try target.jsonData(), as: UTF8.self)), redirected]
                    + space.bindings + [program.binding, draft.id.binding])
        }
    }
}

/// The swap links and held logs a correction can remove along with its rows.
/// They sit outside the program image, so its Undo puts them back from here.
struct SwapRecovery: Sendable {
    struct Slot: Sendable {
        let program, replacement, giver, plan: RecordKey
        let created, week: Int64
        let source: String
        let deletion: String?
    }
    /// An original set that a swap during a sync only hid.
    struct Hidden: Sendable {
        let program, plan: RecordKey
        let source: RecordValue
    }
    var slots = [Slot]()
    var hidden = [Hidden]()
    /// Logs that wait for the server to decide about their set.
    var held = Set<RecordKey>()
}

extension StoreCommand {
    func swapRecovery() throws -> SwapRecovery {
        guard case .account = space.owner, try activeSession() != nil else { return SwapRecovery() }
        func key(_ row: borrowing Row, _ at: Int32) throws -> RecordKey { try row.recordKey(at: at) }
        return SwapRecovery(
            slots: try db.rows("""
                SELECT program_id, typeof(program_id), replacement, typeof(replacement), giver, typeof(giver),
                    plan_id, typeof(plan_id), created_at, week, source, deletion
                FROM workout_swap_slots WHERE owner = ? AND space = ?
                """, space.bindings) { row in
                    guard let source = row.text(10) else { throw StoreError.invalidRecord }
                    return SwapRecovery.Slot(program: try key(row, 0), replacement: try key(row, 2), giver: try key(row, 4),
                                             plan: try key(row, 6), created: row.integer(8), week: row.integer(9),
                                             source: source, deletion: row.text(11))
                },
            hidden: try db.rows("""
                SELECT program_id, typeof(program_id), plan_id, typeof(plan_id), source
                FROM sync_swapped_plans WHERE owner = ? AND space = ?
                """, space.bindings) { row in
                    SwapRecovery.Hidden(program: try key(row, 0), plan: try key(row, 2), source: try RecordValue(json: row.blob(4)))
                },
            held: Set(try db.rows("""
                SELECT local_log FROM sync_returned_plans WHERE owner = ? AND space = ? AND local_log IS NOT NULL
                """, space.bindings) { try RecordValue(json: $0.blob(0)).id }))
    }

    /// Call once every row of the correction is back.
    func restoreSwapRecovery(_ receipt: CorrectionReceipt, _ stamp: TrainingWrite) throws {
        guard case .account = space.owner else { return }
        let program = receipt.program, saved = receipt.recovery
        func current(_ kind: RecordKind, _ id: RecordKey) throws -> (stored: StoredRecord, row: RecordValue)? {
            guard let stored = try record(kind, key: id) else { return nil }
            return (stored, try RecordValue(json: Data(stored.payload.utf8)))
        }
        let before = Dictionary(uniqueKeysWithValues: receipt.changes.filter { $0.kind == .setPlans }.map { ($0.id, $0.before) })

        // Retiring a replacement dropped its links. Without them, giving the
        // sets back later couldn't find the original slots.
        for slot in saved.slots where slot.program == program {
            guard let swap = try current(.exercises, slot.replacement), swap.stored.deletedAt == nil,
                  swap.row["createdAt"].int.map(Int64.init) == slot.created else { continue }
            // The deletion went back in with a newer version. Follow it, or
            // the slot would look deleted by somebody else.
            var deletion = slot.deletion
            if let known = try deletion.map({ try RecordValue(json: Data($0.utf8)) }),
               let plan = try current(.setPlans, slot.plan), (before[slot.plan] ?? plan.row) == known {
                deletion = plan.stored.payload
            }
            try db.execute("""
                INSERT OR REPLACE INTO workout_swap_slots
                (owner, space, program_id, replacement, created_at, giver, week, plan_id, source, deletion)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, space.bindings + [program.binding, slot.replacement.binding, .integer(slot.created),
                                       slot.giver.binding, .integer(slot.week), slot.plan.binding, .text(slot.source),
                                       deletion.map(Value.text) ?? .null])
        }

        // A sync that finished since the change has settled the hidden sets as
        // the giver's. Delete them now, as that sync would have for the swap.
        let stillHidden = try swappedPlans(program), logged = try liveLogPlanIDs()
        for original in saved.hidden where original.program == program && !stillHidden.contains(original.plan) {
            guard !logged.contains(original.plan), let plan = try current(.setPlans, original.plan),
                  plan.row == original.source else { continue }
            try revise(.setPlans, plan.row, stamp) { $0["deletedAt"] = stamp.time }
            try rememberSwapDeletion(plan.row)
        }

        guard receipt.kind == .swappedToday || receipt.kind == .workoutDiscarded || !saved.held.isEmpty else { return }
        // As in unswap: a set logged next waits until its plan is back on the server.
        for change in receipt.changes where change.kind == .setPlans {
            if let plan = try current(.setPlans, change.id), plan.stored.deletedAt == nil, plan.stored.pending != nil {
                try observeReturnedPlan(change.id, program: program)
            }
        }
        for change in receipt.changes where change.kind == .setLogs && saved.held.contains(change.id) {
            if let log = try current(.setLogs, change.id), log.stored.deletedAt == nil, log.stored.pending != nil {
                try rememberReturnedLog(log.row)
            }
        }
    }
}
