import Foundation
import WorkoutDomain

/// What the account status card shows. Pending rows are unsent edits.
/// Refused rows stay on this device and are not sent again until they are
/// edited (S2). Only a refused row's name or date leaves the store.
package struct SyncBacklog: Sendable, Equatable {
    package let pending: Int
    package let refused: Int
    /// The refused rows of the shown space. Only these block a switch.
    package let refusedInSpace: Int
    /// The newest refused changes, at most `listed`.
    package let refusals: [RefusedChange]
    package let lastSyncedAt: Int64?
    package let availability: SpaceAvailability
    /// The exact scope the grant reads, for issuing a matching ScopeToken.
    package let shown: ShownSpace

    package static let listed = 20
}

extension StoreCommand {
    /// Account records plus the shown space only. Never counts another
    /// owner's rows, so a stale badge cannot reveal a previous account.
    package func syncBacklog() throws -> SyncBacklog {
        let scope: [Value] = [.text(space.owner.namespace), .text(space.id)]
        let pending = try db.integer("""
            SELECT count(*) FROM records WHERE owner = ? AND pending IS NOT NULL
                AND (record_set = 'account' OR (record_set = 'space' AND space = ?))
            """, scope)
        let refused = try db.integer("""
            SELECT count(*) FROM records WHERE owner = ? AND refused IS NOT NULL
                AND (record_set = 'account' OR (record_set = 'space' AND space = ?))
            """, scope)
        let inSpace = refused == 0 ? 0 : try db.integer("""
            SELECT count(*) FROM records WHERE owner = ? AND refused IS NOT NULL
                AND record_set = 'space' AND space = ?
            """, scope)
        let refusals = refused == 0 ? [] : try db.rows("""
            SELECT kind, payload, refused FROM records WHERE owner = ? AND refused IS NOT NULL
                AND (record_set = 'account' OR (record_set = 'space' AND space = ?))
            ORDER BY updated_at DESC, kind, id LIMIT ?
            """, scope + [.integer(Int64(SyncBacklog.listed))]) { row -> RefusedChange? in
                guard let kind = row.text(0).flatMap(RecordKind.init(rawValue:)) else { return nil }
                return RefusedChange(kind: kind, row: try RecordValue(json: row.blob(1)), reason: row.text(2) ?? "")
            }.compactMap { $0 }
        let last = try db.first("SELECT synced_at FROM backup_times WHERE synced_owner = ?",
                                [.text(space.owner.namespace)]) { $0.integer(0) }
        return SyncBacklog(pending: Int(pending), refused: Int(refused), refusedInSpace: Int(inSpace),
                           refusals: refusals, lastSyncedAt: last, availability: spaceAvailability, shown: space)
    }
}
