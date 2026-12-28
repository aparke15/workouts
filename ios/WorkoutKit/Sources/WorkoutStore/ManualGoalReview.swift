import Foundation
import WorkoutDomain

/// An opaque ticket for an ordinary pull/push or the interval between a
/// confirmed first load and its acknowledgement. This is package-only. The
/// SQL rehearsal binds the other half to this exact server revision.
package struct ManualGoalReview: Error, Equatable {
    package let local, remote: RecordValue
    package let revision: Int64
    package let space: ShownSpace
    fileprivate let connection: UUID
    fileprivate let previous: StoredRecord

    package func request(_ side: GoalSide) -> RecordValue {
        ["local": local, "remote": remote, "rev": .integer(revision),
         "side": side == .local ? "local" : "remote"]
    }
}

extension StoreCommand {
    package func stagedPlanRevision(_ id: RecordKey) throws -> Int64 {
        guard receiving?.staged == true,
              let revision = try db.first("""
                  SELECT revision FROM staged WHERE owner = ? AND space = ? AND kind = 'setPlans' AND id = ?
                  """, space.bindings + [id.binding], read: { $0.optionalInteger(0) }) ?? nil,
              revision > 0 else { throw GoalReviewError.changed }
        return revision
    }

    package func manualReview(_ rules: ManualGoals, remote: RecordValue, revision: Int64) throws -> ManualGoalReview {
        guard revision > 0, RecordKind.setPlans.isValid(remote),
              let original = try record(.setPlans, key: remote.id), original.refused == nil else {
            throw ManualGoals.Failure.changed
        }
        let local = try RecordValue(json: Data(original.payload.utf8))
        guard try rules.combine(local: local, remote: remote, keepLocalRow: false) == .review else {
            throw ManualGoals.Failure.changed
        }
        return ManualGoalReview(local: local, remote: remote, revision: revision, space: space,
                                connection: db.connectionID, previous: original)
    }

    package func checkManualReview(_ review: ManualGoalReview) throws {
        guard loading == nil, receiving == nil, space == review.space, db.connectionID == review.connection,
              try record(.setPlans, key: review.local.id) == review.previous else { throw ManualGoals.Failure.changed }
    }

    package func acceptManualDecision(_ rules: ManualGoals, review: ManualGoalReview, side: GoalSide,
                                      data: RecordValue, revision: Int64) throws {
        try checkManualReview(review)
        let expected = side == .local ? review.local : review.remote
        guard revision > review.revision, rules.sameSlot(data, expected), data["override"] == expected["override"],
              let at = try rules.clock(data),
              at > (try rules.clock(review.local) ?? -1), at > (try rules.clock(review.remote) ?? -1)
        else { throw ManualGoals.Failure.changed }
        try acceptRemote(.setPlans, data: data, replacing: review.previous)
        try scheduleGoalChange(data)
    }

    package func scheduleGoalChange(_ plan: RecordValue) throws {
        if let program = plan["programId"].key { try scheduleRegeneration(program) }
    }

    /// Return nil to delegate structural replacements and tombstones to
    /// the ordinary row merge. A review aborts the same transaction that
    /// would have advanced the cursor or replaced a pending local edit.
    package func mergeManualPlan(_ rules: ManualGoals, remote: RecordValue, revision: Int64,
                                 preferred: Bool = false, holding: Bool = false,
                                 reviewedAt: Int64? = nil) throws -> Bool? {
        guard let stored = try record(.setPlans, key: remote.id) else { return nil }
        let local = try RecordValue(json: Data(stored.payload.utf8))
        guard rules.sameSlot(local, remote) else { return nil }
        guard stored.refused == nil else { throw ManualGoals.Failure.refused }
        let keep = !preferred && stored.dirty && (local["updatedAt"].number ?? 0) >= (remote["updatedAt"].number ?? 0)
        let next: RecordValue
        switch try rules.combine(local: local, remote: remote, keepLocalRow: keep) {
        case .merged(let row):
            guard !holding else { throw ManualGoals.Failure.changed }
            // Choosing the older version in a trained week is a fresh
            // deliberate edit. Never restamp an automatic merge.
            let chosen = preferred ? remote : local
            if let reviewedAt, row["override"] != chosen["override"] {
                next = try rules.explicit(row, choice: chosen["override"], at: reviewedAt)
            } else { next = row }
        case .review:
            guard holding else { throw try manualReview(rules, remote: remote, revision: revision) }
            next = try rules.withChoice(keep ? local : remote, from: local)
        }
        let pending = next != remote
        guard next != local || pending != stored.dirty else { return false }
        if pending {
            guard RecordKind.setPlans.isValid(next) else { throw StoreError.invalidRecord }
            let payload = String(decoding: try next.jsonData(), as: UTF8.self)
            try replace(.setPlans, payload: payload, value: Payload(payload), pending: version)
        } else {
            try acceptRemote(.setPlans, data: next, replacing: stored)
        }
        if next != local { try scheduleGoalChange(next) }
        return next != local
    }
}
