import Foundation
import WorkoutDomain
import WorkoutStore

package struct Replicated: Sendable {
    package struct Change: Sendable {
        package let kind: RecordKind
        package let data: RecordValue
    }

    package fileprivate(set) var pushed = 0
    package fileprivate(set) var pulled = 0
    package fileprivate(set) var refused = 0
    package fileprivate(set) var changed: [Change] = []
}

extension RecordSet {
    package var kinds: [RecordKind] { RecordKind.allCases.filter { $0.set == self } }
    fileprivate var rpc: String { self == .account ? "push_account_records" : "push_records" }
    fileprivate var table: String { self == .account ? "account_records" : "records" }
}

/// Single record-set passes and the first-load-aware space runner.
/// The package boundary keeps this unavailable to the offline app.
package struct Replicator: Sendable {
    private let store: WorkoutStore
    private let transport: any SyncTransport
    private static let pushLimit = 400, pullLimit = 1_000

    package init(store: WorkoutStore, transport: any SyncTransport) {
        self.store = store
        self.transport = transport
    }

    package func replicate(
        _ set: RecordSet, in space: ShownSpace, pullOnly: Bool = false,
        supportedKinds: Set<RecordKind>? = nil, writable: Set<RecordKind>? = nil
    ) async throws -> Replicated {
        let kinds = set.kinds.filter { supportedKinds?.contains($0) ?? true }
        guard !kinds.isEmpty, supportedKinds?.allSatisfy({ $0.set == set }) != false,
              writable?.allSatisfy({ $0.set == set }) != false else { throw ReplicationError.invalidScope }
        return try await store.withReplication(in: space, set: set) { writer, pass in
            try await round(kinds, pass, writer, pullOnly: pullOnly, writable: writable)
        }
    }

    // The runner owns the same slot from marker creation through the last
    // round. First-load pages never go back to a caller as visible changes.
    package func syncSpace(
        in space: ShownSpace, writable: Set<RecordKind>? = nil,
        stamp: @escaping @Sendable () -> TrainingWrite
    ) async throws {
        guard writable?.allSatisfy({ $0.set == .space }) != false else { throw ReplicationError.invalidScope }
        let kinds = RecordSet.space.kinds
        try await store.withReplication(in: space, set: .space) { writer, pass in
            if let marker = try writer.beginFirstLoad(pass) {
                var initial = Replicated()
                try await pull(kinds, pass, writer, &initial, first: (marker, stamp))
            }
            // Match engine.ts MAX_ROUNDS. A pull may generate plans to push.
            for _ in 0..<3 {
                let result = try await round(kinds, pass, writer, pullOnly: false, writable: writable)
                let programs = Set(result.changed.compactMap { change -> RecordKey? in
                    guard change.kind != .setPlans, change.kind != .workouts else { return nil }
                    return change.kind.program(of: change.data)
                })
                let pending = try writer.replicationCommand(pass) { tx in
                    if !programs.isEmpty { try tx.regenerateSynced(programs.sorted(), stamp()) }
                    return try tx.hasPendingSpaceRows()
                }
                if !pending { break }
            }
        }
    }

    private func round(_ kinds: [RecordKind], _ pass: ReplicationPass, _ writer: isolated WorkoutStore,
                       pullOnly: Bool, writable: Set<RecordKind>?) async throws -> Replicated {
        var result = Replicated()
        if !pullOnly {
            if let writable {
                try writer.replicationCommand(pass) { tx in
                    try tx.dropUnwritable(pass.set, kinds: kinds.filter { !writable.contains($0) })
                }
            }
            // Edits may arrive for a later kind while an earlier push is suspended.
            for kind in kinds where writable?.contains(kind) != false {
                try await push(kind, pass, writer, &result)
            }
        }
        try await pull(kinds, pass, writer, &result)
        return result
    }

    private func send(_ request: RecordValue, _ pass: ReplicationPass, _ writer: isolated WorkoutStore,
                      limit: Int, loading: FirstLoad? = nil) async throws -> [RecordValue] {
        let bytes = try request.jsonData()
        // Check scope at dispatch too. No database transaction crosses the await.
        try writer.replicationCommand(pass, loading: loading) { _ in }
        let response = try await transport.send(bytes, in: pass.space, set: pass.set)
        try Task.checkCancellation()
        guard let rows = try RecordValue(json: response).elements, rows.count <= limit
        else { throw ReplicationError.invalidResponse }
        return rows
    }

    private struct Sent: Sendable {
        let data: RecordValue
        let pending: Int64

        func request(_ kind: RecordKind) -> RecordValue {
            ["kind": .string(kind.rawValue), "id": data["id"], "data": data, "updated_at": data["updatedAt"]]
        }
    }

    private func push(_ kind: RecordKind, _ pass: ReplicationPass, _ writer: isolated WorkoutStore,
                      _ result: inout Replicated) async throws {
        let keys = try writer.replicationCommand(pass) { try $0.pendingKeys(kind) }
        for start in stride(from: 0, to: keys.count, by: Self.pushLimit) {
            let batch = keys[start..<min(start + Self.pushLimit, keys.count)]
            let (sent, cursor) = try writer.replicationCommand(pass) { tx in
                let rows = try batch.compactMap { id -> Sent? in
                    guard let row = try tx.record(kind, key: id), let pending = row.pending else { return nil }
                    let data = try RecordValue(json: Data(row.payload.utf8))
                    guard data.id == id else { throw StoreError.invalidRecord }
                    return Sent(data: data, pending: pending)
                }
                return try (rows, tx.cursor(pass.set))
            }
            guard !sent.isEmpty else { continue }
            let request: RecordValue = ["rpc": .string(pass.set.rpc), "rows": .array(sent.map { $0.request(kind) })]
            let reply = try await send(request, pass, writer, limit: sent.count)
            let decisions = try PushReply(reply, kind: kind, sent: sent)
            let changes = try writer.replicationCommand(pass) { tx in
                guard try tx.cursor(pass.set) == cursor else { throw ReplicationError.staleCursor }
                var changed = [Replicated.Change]()
                for item in sent {
                    try Task.checkCancellation()
                    let id = item.data.id
                    // Even an edit at the same millisecond gets a new pending version.
                    guard let current = try tx.record(kind, key: id), current.pending == item.pending,
                          try RecordValue(json: Data(current.payload.utf8)) == item.data else { continue }
                    if let winner = decisions.winners[id] {
                        try tx.acceptRemote(kind, data: winner)
                        changed.append(.init(kind: kind, data: winner))
                    } else {
                        try tx.settle(kind, key: id, pending: item.pending, refused: decisions.refused[id])
                    }
                }
                return changed
            }
            result.pushed += sent.count - decisions.winners.count - decisions.refused.count
            result.refused += decisions.refused.count
            result.changed += changes
        }
    }

    private struct PushReply: Sendable {
        var refused = [RecordKey: String]()
        var winners = [RecordKey: RecordValue]()

        init(_ rows: [RecordValue], kind: RecordKind, sent: [Sent]) throws {
            var outstanding = Set(sent.map { $0.data.id })
            for row in rows {
                // A malformed or ambiguous push response cannot acknowledge a local edit.
                guard row["kind"] == .string(kind.rawValue), let id = row["id"].key,
                      outstanding.remove(id) != nil,
                      let revision = row["rev"].int, revision >= 0 else { throw ReplicationError.invalidResponse }
                // The web adapter maps SQL's NULL refusal revision to zero.
                if let reason = row["refused"].text, !reason.isEmpty {
                    refused[id] = reason
                } else {
                    guard revision > 0, row["refused"] == .null, let data = row.storable(kind) else {
                        throw ReplicationError.invalidResponse
                    }
                    winners[id] = data
                }
            }
        }
    }

    private func pull(_ kinds: [RecordKind], _ pass: ReplicationPass, _ writer: isolated WorkoutStore,
                      _ result: inout Replicated,
                      first: (marker: FirstLoad, stamp: @Sendable () -> TrainingWrite)? = nil) async throws {
        let set = pass.set
        var saved = try writer.replicationCommand(pass, loading: first?.marker) { try $0.cursor(set) }
        var cursor = SyncCursor.start(saved, kinds: kinds)
        while true {
            let previous = saved, start = cursor
            let request: RecordValue = [
                "table": .string(set.table), "after": .integer(start.revision),
                "limit": .integer(Int64(Self.pullLimit)), "kinds": .strings(kinds.map(\.rawValue)),
            ]
            let rows = try await send(request, pass, writer, limit: Self.pullLimit, loading: first?.marker)
            let page = try PullPage(rows, start: start)
            let changes = try writer.replicationCommand(pass, loading: first?.marker) { tx in
                guard try tx.cursor(set) == previous else { throw ReplicationError.staleCursor }
                let changes = try page.apply(tx, catchUp: start.catchUp, loading: first?.marker)
                if previous != page.cursor {
                    try tx.setCursor(set, revision: page.cursor.revision, knownKinds: kinds, catchUp: page.cursor.catchUp)
                }
                if rows.isEmpty, let first {
                    if first.marker.staged {
                        try tx.mergeStaged { kind, data in
                            _ = try PullPage.merge(tx, kind, data)
                        }
                    }
                    try tx.finishFirstLoad(first.stamp())
                }
                return changes
            }
            result.pulled += changes.count
            result.changed += changes
            // A server cap may give us several short pages. Only an empty page ends a pass.
            if rows.isEmpty { return }
            saved = page.cursor
            cursor = page.cursor
        }
    }
}

extension RecordValue {
    func storable(_ kind: RecordKind) -> RecordValue? {
        let data = self["data"]
        guard data["id"] == self["id"], kind.isValid(data), data["updatedAt"] == self["updated_at"],
              var fields = data.fields else { return nil }
        fields["dirty"] = nil
        return .object(fields)
    }
}
