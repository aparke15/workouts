import WorkoutDomain

/// What the backup reminder needs to know (web BackupNudge.tsx).
public struct BackupFacts: Sendable, Equatable {
    /// When the oldest program, weigh-in or timer shown on this phone was made.
    public var firstDataAt: Int64?
    /// When a backup file was last saved from this phone.
    public var exportedAt: Int64?
    public var snoozedUntil: Int64?
    /// When the account shown last finished a sync on this phone.
    public var syncedAt: Int64?
    /// An account is shown, so a sync counts as leaving the phone.
    public var signedIn = false

    public static let snooze: Int64 = 7 * 86_400_000

    public func remind(at now: Int64) -> Bool {
        func value(_ at: Int64?) -> RecordValue { at.map(RecordValue.integer) ?? .null }
        return BackupRules.shouldNudge([
            "firstDataAt": value(firstDataAt), "lastExportAt": value(exportedAt),
            "snoozedUntil": value(snoozedUntil), "lastSyncedAt": value(syncedAt),
            "syncOn": .bool(signedIn), "workoutInProgress": false, "now": .integer(now),
        ])
    }
}

extension StoreCommand {
    func backupFacts() throws -> BackupFacts {
        var facts = try db.first("""
            SELECT exported_at, snoozed_until, CASE WHEN synced_owner = ? THEN synced_at END FROM backup_times
            """, [.text(space.owner.namespace)]) { row in
                BackupFacts(exportedAt: row.optionalInteger(0), snoozedUntil: row.optionalInteger(1),
                            syncedAt: row.optionalInteger(2))
            } ?? BackupFacts()
        if case .account = space.owner { facts.signedIn = true }
        for (set, kind) in [(RecordSet.space, RecordKind.programs), (.account, .bodyEntries), (.account, .timers)] {
            // Spelled like record_key, so it reads only these rows.
            let first = try db.first("""
                SELECT CAST(min(made) AS INTEGER) FROM (
                    SELECT json_extract(payload, '$.createdAt') AS made FROM records
                    WHERE owner = ? AND record_set = ? AND ifnull(space, '') = ifnull(?, '') AND kind = ?
                        AND deleted_at IS NULL)
                WHERE typeof(made) IN ('integer', 'real')
                """, space.scope(set) + [.text(kind.rawValue)]) { $0.optionalInteger(0) } ?? nil
            if let first { facts.firstDataAt = min(facts.firstDataAt ?? first, first) }
        }
        return facts
    }
}

/// These belong to the phone, not to the space on screen. They don't move its
/// version, so an open review or edit stays current.
extension WorkoutStore {
    /// Call after the file is saved, never when the export opens.
    public func noteBackup(at: Int64) throws {
        try database.transaction {
            try database.execute("UPDATE backup_times SET exported_at = ?", [.integer(at)])
        }
    }

    public func snoozeBackupReminder(until: Int64) throws {
        try database.transaction {
            try database.execute("UPDATE backup_times SET snoozed_until = ?", [.integer(until)])
        }
    }

    /// Ignored if another account, or none, is shown by now.
    package func noteSync(at: Int64, owner: ShownSpace.Owner) throws {
        try database.transaction {
            guard try shownSpace().owner == owner else { return }
            try database.execute("UPDATE backup_times SET synced_owner = ?, synced_at = ?",
                                 [.text(owner.namespace), .integer(at)])
        }
    }
}
