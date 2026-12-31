import Darwin
import Foundation
import os

/// Connections to the same SQLite file share one native runner. Process
/// termination drops all grants and outstanding tasks. Durable identity
/// and destructive operations live in SQLite. No lock spans an await.
final class SyncGate: Sendable {
    private struct File: Hashable {
        let device: dev_t
        let inode: ino_t
        let created: Int
        let nanos: Int
    }
    private let file: File

    private init(file: File) { self.file = file }

    // A failed first write must outlive even the last open connection.
    // Retain only the denied scope until SQLite takes over. Include file
    // creation time so a recycled inode does not inherit a removal.
    private static let removals = OSAllocatedUnfairLock(initialState: [File: ShownSpace]())

    var unrecordedRemoval: ShownSpace? {
        get { Self.removals.withLock { $0[file] } }
        set { Self.removals.withLock { $0[file] = newValue } }
    }

    private struct Entry: Sendable { weak var value: SyncGate? }
    private static let gates = OSAllocatedUnfairLock(initialState: [File: Entry]())

    static func shared(_ url: URL) throws -> SyncGate {
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw StoreError.unusable }
        let file = File(device: info.st_dev, inode: info.st_ino,
                        created: info.st_birthtimespec.tv_sec, nanos: info.st_birthtimespec.tv_nsec)
        return gates.withLock { entries in
            if let gate = entries[file]?.value { return gate }
            let gate = SyncGate(file: file)
            entries = entries.filter { $0.value.value != nil }
            entries[file] = Entry(value: gate)
            return gate
        }
    }

    struct State: Sendable {
        var coordinator: AccountLease?
        var membershipVerified = false
        var binding: SyncBinding?
        var grant: RestoreSession?
        var run: Run?

        mutating func invalidate() {
            coordinator = nil
            membershipVerified = false
            binding = nil
            grant = nil
            run = nil
        }

        func check(_ pass: ReplicationPass, removal: Bool = false) throws {
            guard run === pass.run, removal || binding?.valid() != false else { throw ReplicationError.invalidated }
        }
    }
    final class Run: Sendable {
        let transition: Bool
        init(transition: Bool) { self.transition = transition }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    func locked<T>(_ body: (inout State) throws -> T) rethrows -> T {
        try state.withLockUnchecked(body)
    }
}

/// A trusted synthetic session provides one identity for the entire
/// binding. Equal account strings alone cannot re-authorize a delayed RPC.
package final class SyncBinding: Sendable {
    package let space: ShownSpace
    let valid: @Sendable () -> Bool
    private let role = OSAllocatedUnfairLock(initialState: (client: false, trainsClient: false))

    /// From the latest membership list read under this binding, or the one
    /// saved for this space when it opened without a connection. A signed-in
    /// store never opens before either, so false means the account may edit.
    package var isClient: Bool { role.withLock { $0.client } }
    /// A client's space seen by their trainer. The notes there are the client's.
    package var trainsClient: Bool { role.withLock { $0.trainsClient } }
    package func recordRole(isClient: Bool, trainsClient: Bool) { role.withLock { $0 = (isClient, trainsClient) } }

    init(_ space: ShownSpace, valid: @escaping @Sendable () -> Bool = { true }) {
        self.space = space
        self.valid = valid
    }
}

extension WorkoutStore {
    /// Explicit grant from the trusted coordinator, never inferred from
    /// the database at run start or obtained from a portable file.
    package func bindSync(account: String, in space: ShownSpace) throws -> SyncBinding {
        guard !account.isEmpty, space.owner == .account(account), !space.id.isEmpty else {
            throw ReplicationError.invalidScope
        }
        return try gate.locked { state in
            try requireUnmanaged()
            guard try shownSpace() == space else { throw StoreError.wrongSpace }
            state.invalidate()
            let binding = SyncBinding(space)
            state.binding = binding
            return binding
        }
    }

    /// Signed-in consumers must name their grant even on reads. A
    /// replacement session can have the very same shown generation.
    package func sessionCommand<T: Sendable>(
        _ binding: SyncBinding, _ body: @Sendable (borrowing StoreCommand) throws -> T
    ) throws -> T {
        try gate.locked { state in
            guard state.binding === binding, binding.valid(), state.coordinator == nil || state.membershipVerified
            else { throw ReplicationError.invalidated }
            return try authorizedCommand(in: binding.space, binding: binding, body)
        }
    }

    package func revokeSync(_ binding: SyncBinding) {
        gate.locked { state in
            if state.binding === binding { state.invalidate() }
        }
    }

    package func withSyncRun<T: Sendable>(
        _ binding: SyncBinding, transition: Bool = false,
        _ body: @Sendable (isolated WorkoutStore, ReplicationPass) async throws -> T
    ) async throws -> T {
        try await withReplication(in: binding.space, set: .account, binding: binding, transition: transition, body)
    }
}
