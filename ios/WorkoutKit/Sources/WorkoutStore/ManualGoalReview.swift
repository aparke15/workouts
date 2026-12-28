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
    // Only ordinary comparisons have a visible context. A staged load
    // already revalidates the entire restore in its own transaction.
    private(set) var context: RecordValue?
    private(set) var displayed: RecordValue?

    func bound(to context: RecordValue, displaying rows: RecordValue) -> Self {
        var copy = self
        copy.context = context
        copy.displayed = rows
        return copy
    }

    package func request(_ side: GoalSide) -> RecordValue {
        var body: RecordValue.Fields = ["local": local, "remote": remote, "rev": .integer(revision),
                                        "side": side == .local ? "local" : "remote"]
        body["binding"] = context?["binding"]
        return .object(body)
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
        if let displayed = review.displayed, try manualContext(review.local) != displayed {
            throw ManualGoals.Failure.changed
        }
    }

    func manualContext(_ slot: RecordValue) throws -> RecordValue {
        guard let program = slot["programId"].key, let exercise = slot["exerciseId"].key else {
            throw StoreError.invalidRecord
        }
        let parent = try goalRow(.programs, program) ?? .null
        let move = try goalRow(.exercises, exercise) ?? .null
        let day = try move["dayId"].key.flatMap { try goalRow(.days, $0) } ?? .null
        let logs = try liveRows(.setLogs, program: program).filter {
            $0["exerciseId"] == slot["exerciseId"] && $0["week"] == slot["week"]
        }
        return ["program": parent, "exercise": move, "day": day, "logs": .array(logs)]
    }

    /// A client accepts the current trainer value locally. They cannot
    /// submit a decision or advance the trainer's manual clock.
    package func useTrainerGoal(_ rules: ManualGoals, review: ManualGoalReview, current: RecordValue) throws {
        try checkManualReview(review)
        guard review.context == current, current["binding"]["role"] == "client" else {
            throw ManualGoals.Failure.changed
        }
        let keep = review.previous.dirty &&
            (review.local["updatedAt"].number ?? 0) >= (review.remote["updatedAt"].number ?? 0)
        let next = try rules.withChoice(keep ? review.local : review.remote, from: review.remote)
        if next == review.remote {
            try acceptRemote(.setPlans, data: next, replacing: review.previous)
        } else {
            guard RecordKind.setPlans.isValid(next) else { throw StoreError.invalidRecord }
            let payload = String(decoding: try next.jsonData(), as: UTF8.self)
            try replace(.setPlans, payload: payload, value: Payload(payload), pending: version)
        }
        try scheduleGoalChange(next)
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
