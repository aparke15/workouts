import Foundation

/// Counts for the account status card. No payload, ID or refusal reason
/// leaves the store. Pending rows are unsent edits. Refused rows stay on
/// this device and are not sent again until they are edited (S2).
package struct SyncBacklog: Sendable, Equatable {
    package let pending: Int
    package let refused: Int
    package let availability: SpaceAvailability
    /// The exact scope the grant reads, for issuing a matching ScopeToken.
    package let shown: ShownSpace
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
        return SyncBacklog(pending: Int(pending), refused: Int(refused), availability: spaceAvailability, shown: space)
    }
}
