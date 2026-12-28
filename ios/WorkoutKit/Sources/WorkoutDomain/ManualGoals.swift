/// #111 rehearsal. A plan's generated numbers and the person's decision
/// about an override have independent histories. No production caller can
/// opt in. The synthetic transport also checks the protocol at write time.
package struct ManualGoals: Sendable, Equatable {
    package static let protocolVersion: Int = 2
    private init() {}

    #if DEBUG
    package static func rehearsal(web: Int, iphone: Int, server: Int) throws -> Self {
        guard web == protocolVersion, iphone == protocolVersion, server == protocolVersion else { throw Failure.updateRequired }
        return Self()
    }
    #endif

    package enum Failure: Error, Equatable {
        case updateRequired, invalidClock, changed, refused
    }

    package enum Result: Sendable, Equatable {
        case merged(RecordValue)
        case review
    }

    private static let maximum: Int64 = 9_007_199_254_740_991

    /// Missing metadata is historical uncertainty. Only a newly generated,
    /// never-edited slot can carry zero. A positive time can record a clear.
    package func clock(_ row: RecordValue) throws -> Int64? {
        guard row.has("overrideAt") else { return nil }
        guard let time = row["overrideAt"].int, time >= 0, time <= Self.maximum,
              time > 0 || row["override"] == .null else { throw Failure.invalidClock }
        return Int64(time)
    }

    package func sameSlot(_ a: RecordValue, _ b: RecordValue) -> Bool {
        a.live && b.live && ["id", "programId", "exerciseId", "week", "setNumber", "createdAt"]
            .allSatisfy { a.fields?[$0] == b.fields?[$0] }
    }

    package func withChoice(_ base: RecordValue, from source: RecordValue) throws -> RecordValue {
        guard var fields = base.fields else { throw Failure.changed }
        fields["override"] = source["override"] == .null ? nil : source["override"]
        fields["overrideAt"] = source.fields?["overrideAt"]
        return .object(fields)
    }

    package func combine(local: RecordValue, remote: RecordValue, keepLocalRow: Bool) throws -> Result {
        let base = keepLocalRow ? local : remote
        guard sameSlot(local, remote) else { return .merged(base) }
        let a = try clock(local), b = try clock(remote)
        if local["override"] != remote["override"], a == nil || b == nil || a == b { return .review }
        return try .merged(withChoice(base, from: (a ?? -1) > (b ?? -1) ? local : remote))
    }

    /// Called at the manual command boundary only, never for a pull,
    /// generated goal, imported backup, or an unrelated edit to a plan.
    package func explicit(_ plan: RecordValue, choice: RecordValue?, at now: Int64) throws -> RecordValue {
        let time = max(now, (try clock(plan) ?? -1) + 1)
        guard plan.live, time > 0, time <= Self.maximum, var fields = plan.fields else {
            throw Failure.invalidClock
        }
        fields["overrideAt"] = .integer(time)
        fields["override"] = choice == .null ? nil : choice
        if (plan["updatedAt"].number ?? 0) < Double(now) { fields["updatedAt"] = .integer(now) }
        return .object(fields)
    }
}
