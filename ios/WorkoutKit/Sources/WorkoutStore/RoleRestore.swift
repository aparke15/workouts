import Foundation
import WorkoutDomain

// Package-only until session, membership and restored-goal reconciliation
// are available. Neither the file nor an app view can supply authority.
package enum RestoreMembership: Sendable {
    case trainer(spaceID: String, personal: Bool)
    case client(spaceID: String)
    case awaitingFirstSpace
}

package enum RestoreSelection: Sendable, Equatable {
    case section(Int, includeAccount: Bool)
    case accountOnly

    var includeAccount: Bool {
        switch self {
        case .section(_, let include): include
        case .accountOnly: true
        }
    }
}

package enum RoleRestoreError: Error, Equatable {
    case noSession, wrongAccount, wrongMembership, invalidSection, denied(String), confirmationMismatch
}

// Each installation has a new identity, even after revocation and rejoining
// the same space. The session is never persisted or obtained from a backup.
final class RestoreSession: Sendable {
    let accountID: RecordKey
    let destination: ShownSpace
    let membership: RestoreMembership

    fileprivate init(accountID: String, destination: ShownSpace, membership: RestoreMembership) {
        self.accountID = RecordKey(accountID)
        self.destination = destination
        self.membership = membership
    }

    fileprivate func context(in space: ShownSpace) throws -> RecordValue {
        guard case .account(let owner) = space.owner, !owner.isEmpty, RecordKey(owner) == accountID
        else { throw RoleRestoreError.wrongAccount }
        guard space.generation == destination.generation,
              space.id.utf8.elementsEqual(destination.id.utf8) else { throw StoreError.wrongSpace }
        let shown: RecordValue
        switch membership {
        case .awaitingFirstSpace:
            // Account-scoped staging before the first space is shown. Never
            // fall back to the anonymous phone or an existing trainer space.
            guard space.id == ShownSpace.local.id else { throw RoleRestoreError.wrongMembership }
            shown = .null
        case .trainer(let id, let personal):
            shown = ["id": .string(id), "role": "trainer", "personal": .bool(personal)]
        case .client(let id):
            shown = ["id": .string(id), "role": "client", "personal": false]
        }
        if shown != .null {
            guard !space.id.isEmpty, space.id != ShownSpace.local.id, shown["id"] == .string(space.id)
            else { throw RoleRestoreError.wrongMembership }
        }
        return ["syncOn": true, "shown": shown]
    }

    fileprivate func asClient(for section: RecordValue?, in space: ShownSpace) throws -> Bool {
        let context = try context(in: space)
        guard let section else { return false } // Explicit account-only restore.
        let target = BackupRules.restoreTarget(section: section, context: context)
        guard target["ok"] == true else {
            throw RoleRestoreError.denied(target["why"].text ?? "Switch to the matching space.")
        }
        return target["asClient"] == true
    }
}

package struct RoleRestorePreview: Sendable {
    package let destination: ShownSpace
    package var membership: RestoreMembership { session.membership }
    package let selection: RestoreSelection
    package let section: RecordValue?
    package let source, exportedAt, skipped: RecordValue
    package let summary: [String]
    package let availableAccountRows: Int
    package let asClient: Bool
    package var changes: Int { plan["put"].elements?.count ?? 0 }
    package var spaceCounts: RecordValue { plan["space"] }
    package var accountCounts: RecordValue { plan["account"] }
    fileprivate let session: RestoreSession
    fileprivate let revision: Int64
    fileprivate let plan: RecordValue
}

extension WorkoutStore {
    // The trusted coordinator must install a fresh membership after a switch
    // or sign-in, and revoke on sign-out or loss of access. No app caller yet.
    package func installRestoreSession(accountID: String, membership: RestoreMembership, in space: ShownSpace,
                                       binding: SyncBinding? = nil) throws {
        try gate.locked { state in
            if let binding {
                guard state.binding === binding, binding.space == space else { throw ReplicationError.invalidated }
            }
            if let previous = restoreSession, state.grant === previous {
                state.grant = nil
                state.run = nil
                restoreSession = nil
            }
            let session = RestoreSession(accountID: accountID, destination: space, membership: membership)
            try command(in: space) { tx in
                _ = try session.context(in: tx.space)
            }
            state.invalidate()
            state.binding = binding
            state.grant = session
            restoreSession = session
        }
    }

    package func revokeRestoreSession() {
        gate.locked { state in
            if let restoreSession, state.grant === restoreSession {
                state.invalidate()
            } else if state.grant == nil && state.binding == nil {
                // The original S1–S3 harness has no bound session.
                state.run = nil
            }
            restoreSession = nil
        }
    }

    package func previewRoleRestore(
        _ data: Data, in space: ShownSpace, selection: RestoreSelection, now: Int64
    ) throws -> RoleRestorePreview {
        try Task.checkCancellation()
        guard let session = restoreSession else { throw RoleRestoreError.noSession }
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        let rules = BackupRules()
        let parsed = try rules.parse(RecordValue(json: data), now: now)
        let file = parsed["backup"]
        let section: RecordValue?
        switch selection {
        case .section(let index, _):
            guard let sections = file["spaces"].elements, sections.indices.contains(index)
            else { throw RoleRestoreError.invalidSection }
            section = sections[index]
        case .accountOnly:
            section = nil
        }

        return try gate.locked { state in
            guard state.grant === session else { throw PhoneBackupError.stalePreview }
            return try command(in: space) { tx in
                let client = try session.asClient(for: section, in: tx.space)
                try tx.checkRestoreReady()
                let plan = try tx.planRestore(section: section ?? .null,
                                              account: selection.includeAccount ? file["account"] : [:], asClient: client)
                // Retain the selected identity and immutable plan, not other sections' rows.
                let info = section?.fields.map { RecordValue.object($0.filter { $0.key != "records" }) }
                return RoleRestorePreview(
                    destination: space, selection: selection, section: info,
                    source: file["source"], exportedAt: file["exportedAt"], skipped: parsed["skipped"],
                    summary: rules.summarize(file), availableAccountRows: rules.rowCount(file["account"]),
                    asClient: client, session: session, revision: tx.version - 1, plan: plan)
            }
        }
    }

    // Confirm the intended account and exact section/account choice independently
    // of the file. A changed destination, grant or revision requires a new review.
    package func confirmRoleRestore(
        _ preview: RoleRestorePreview, confirmedOwner: String, selection: RestoreSelection, _ stamp: TrainingWrite
    ) throws -> Int {
        guard let current = restoreSession else { throw RoleRestoreError.noSession }
        return try gate.locked { state in
            guard state.grant === current else { throw PhoneBackupError.stalePreview }
            let merged = try command(in: preview.destination) { tx in
                guard current === preview.session else { throw PhoneBackupError.stalePreview }
                guard RecordKey(confirmedOwner) == current.accountID else { throw RoleRestoreError.wrongAccount }
                guard selection == preview.selection else { throw RoleRestoreError.confirmationMismatch }
                let client = try current.asClient(for: preview.section, in: tx.space)
                guard client == preview.asClient else { throw PhoneBackupError.stalePreview }
                try tx.checkRestoreReady()
                let count = try tx.applyRestore(preview.plan, revision: preview.revision, asClient: client, stamp).merged
                // Synthetic B3 can exercise role rules. Do not let a later
                // sync publish a freshly regenerated, restored goal (#109/#111).
                if preview.plan["put"].elements?.contains(where: {
                    $0["kind"].text.flatMap(RecordKind.init(rawValue:))?.set == .space
                }) == true {
                    try tx.db.execute("INSERT OR IGNORE INTO restored_programs VALUES (?, ?)", tx.space.bindings)
                }
                return count
            }
            // A bound grant ends with its session. Consume both only
            // after commit, while the shared gate still excludes other
            // connections. Unbound B3 replay can continue to re-preview.
            if state.binding != nil {
                state.invalidate()
                restoreSession = nil
            } else {
                state.run = nil
            }
            return merged
        }
    }
}
