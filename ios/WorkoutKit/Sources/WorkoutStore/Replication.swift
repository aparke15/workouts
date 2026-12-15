import Foundation
import WorkoutDomain

package enum ReplicationError: Error, Equatable {
    case invalidScope, busy, invalidated, loading, staleCursor, invalidResponse
}

/// One writer owns the pass across suspensions. Identity is independent of the
/// data version so a local edit during a request can still commit.
package final class ReplicationPass: Sendable {
    package let space: ShownSpace
    package let set: RecordSet

    fileprivate init(space: ShownSpace, set: RecordSet) {
        self.space = space
        self.set = set
    }
}

extension WorkoutStore {
    package func withReplication<T: Sendable>(
        in space: ShownSpace, set: RecordSet,
        _ body: @Sendable (isolated WorkoutStore, ReplicationPass) async throws -> T
    ) async throws -> T {
        guard case .account(let account) = space.owner, !account.isEmpty, !space.id.isEmpty,
              set == .account || space.id != ShownSpace.local.id else { throw ReplicationError.invalidScope }
        guard replicationPass == nil else { throw ReplicationError.busy }
        let pass = ReplicationPass(space: space, set: set)
        replicationPass = pass
        defer { if replicationPass === pass { replicationPass = nil } }
        return try await body(self, pass)
    }

    package func replicationCommand<T: Sendable>(
        _ pass: ReplicationPass, _ body: @Sendable (borrowing StoreCommand) throws -> T
    ) throws -> T {
        guard replicationPass === pass else { throw ReplicationError.invalidated }
        return try command(in: pass.space) { tx in
            // A staged first load requires its own merge and visibility rules (S3).
            if pass.set == .space, try tx.db.integer(
                "SELECT count(*) FROM loading WHERE owner = ? AND space = ?", tx.space.bindings
            ) > 0 { throw ReplicationError.loading }
            return try body(tx)
        }
    }
}

extension StoreCommand {
    /// Snapshot keys only. Each batch reads the current payload and pending
    /// version immediately before dispatch, including any edits to later keys.
    package func pendingKeys(_ kind: RecordKind) throws -> [RecordKey] {
        try db.rows("""
            SELECT id, typeof(id) FROM records WHERE owner = ? AND record_set = ?
                AND ifnull(space, '') = ifnull(?, '') AND kind = ? AND pending IS NOT NULL
            """, space.scope(kind.set) + [.text(kind.rawValue)]) { row -> RecordKey in
                try Task.checkCancellation()
                if row.text(1) == "blob" {
                    // RecordKey.binding stores unpaired UTF-16 in big-endian order.
                    let bytes = row.blob(0)
                    guard bytes.count.isMultiple(of: 2) else { throw StoreError.invalidRecord }
                    return RecordKey(utf16: stride(from: 0, to: bytes.count, by: 2).map {
                        (UInt16(bytes[$0]) << 8) | UInt16(bytes[$0 + 1])
                    })
                }
                guard let text = row.text(0) else { throw StoreError.invalidRecord }
                return RecordKey(text)
            }.sorted()
    }

    package func acceptRemote(_ kind: RecordKind, data: RecordValue) throws {
        guard kind.isValid(data) else { throw StoreError.invalidRecord }
        let payload = String(decoding: try data.jsonData(), as: UTF8.self)
        try replace(kind, payload: payload, value: Payload(payload), pending: nil)
    }
}

extension StoreCommand {
    /// Only when the coordinator explicitly supplies a writable subset. As
    /// on web, force a pull from zero if any disallowed local edits are removed.
    package func dropUnwritable(_ set: RecordSet, kinds: [RecordKind]) throws {
        var reset = false
        for kind in kinds {
            guard kind.set == set else { throw StoreError.invalidRecord }
            let before = db.changes
            try db.execute("""
                DELETE FROM records WHERE owner = ? AND record_set = ? AND ifnull(space, '') = ifnull(?, '')
                    AND kind = ? AND pending IS NOT NULL
                """, space.scope(set) + [.text(kind.rawValue)])
            if db.changes != before { reset = true }
        }
        if reset {
            try db.execute("""
                DELETE FROM cursors WHERE owner = ? AND record_set = ? AND ifnull(space, '') = ifnull(?, '')
                """, space.scope(set))
        }
    }
}
