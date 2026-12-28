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
    private let dispatch: @Sendable (
        Data, ReplicationPass, isolated WorkoutStore, FirstLoad?
    ) async throws -> Data
    /// Confirms the space is still this account's after a refused push.
    private let recheck: @Sendable (ReplicationPass, isolated WorkoutStore) async throws -> Void
    private static let pushLimit = 400, pullLimit = 1_000

    package init(store: WorkoutStore, transport: any SyncTransport) {
        self.store = store
        self.dispatch = { bytes, pass, writer, loading in
            try writer.replicationCommand(pass, loading: loading) { _ in }
            return try await transport.send(bytes, in: pass.space, set: pass.set)
        }
        self.recheck = { _, _ in }
    }

    init(store: WorkoutStore, lifecycle: SyncLifecycle) {
        self.store = store
        self.dispatch = { bytes, pass, writer, loading in
            let response = try await lifecycle.send(.records(pass.set, bytes), pass, writer, loading: loading)
            guard case .records(let data) = response else { throw ReplicationError.invalidResponse }
            return data
        }
        self.recheck = { pass, writer in try await lifecycle.recheckMembership(pass, writer) }
    }

    func syncBound(_ writer: isolated WorkoutStore, _ pass: ReplicationPass, client: Bool,
                   resolution: GoalResolution? = nil,
                   stamp: @escaping @Sendable () -> TrainingWrite) async throws {
        _ = try await round(RecordSet.account.kinds, pass, writer, pullOnly: false, writable: nil)
        guard pass.space.id != ShownSpace.local.id else { return }
        let writable: Set<RecordKind>? = client ? Set(RecordSet.space.kinds).subtracting([.noteReplies]) : nil
        try await runSpace(writer, pass.spacePass(), writable: writable, client: client,
                           resolution: resolution, stamp: stamp)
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
        in space: ShownSpace, writable: Set<RecordKind>? = nil, resolution: GoalResolution? = nil,
        stamp: @escaping @Sendable () -> TrainingWrite
    ) async throws {
        guard writable?.allSatisfy({ $0.set == .space }) != false else { throw ReplicationError.invalidScope }
        try await store.withReplication(in: space, set: .space) { writer, pass in
            try await runSpace(writer, pass, writable: writable, resolution: resolution, stamp: stamp)
        }
    }

    private func runSpace(_ writer: isolated WorkoutStore, _ pass: ReplicationPass, writable: Set<RecordKind>?,
                          client: Bool = false, resolution: GoalResolution? = nil,
                          stamp: @escaping @Sendable () -> TrainingWrite) async throws {
        let kinds = RecordSet.space.kinds
        let settlement = Settlement(stamp: stamp, mayWritePlans: writable?.contains(.setPlans) != false,
                                    mayCopy: !client && writable?.isSuperset(of: kinds) != false,
                                    client: client, resolution: resolution)
        let first = try writer.beginFirstLoad(pass)
        if resolution != nil, first?.staged != true { throw GoalReviewError.changed }
        if let marker = first {
            var initial = Replicated()
            try await pull(kinds, pass, writer, &initial, first: marker, settlement: settlement)
        }
        // Match engine.ts MAX_ROUNDS. A pull may generate plans to push.
        for _ in 0..<3 {
            _ = try await round(kinds, pass, writer, pullOnly: false, writable: writable, settlement: settlement)
            let pending = try writer.replicationCommand(pass) { try $0.hasPushableSpaceRows() }
            if !pending { break }
        }
    }

    private struct Settlement: Sendable {
        let stamp: @Sendable () -> TrainingWrite
        let mayWritePlans, mayCopy, client: Bool
        let resolution: GoalResolution?
    }

    private func round(_ kinds: [RecordKind], _ pass: ReplicationPass, _ writer: isolated WorkoutStore,
                       pullOnly: Bool, writable: Set<RecordKind>?, settlement: Settlement? = nil) async throws -> Replicated {
        var result = Replicated()
        if !pullOnly {
            if let writable {
                try writer.replicationCommand(pass) { tx in
                    try tx.dropUnwritable(pass.set, kinds: kinds.filter { !writable.contains($0) })
                }
            }
            // Edits may arrive for a later kind while an earlier push is suspended.
            var copies = [RecordKey]()
            for kind in kinds where writable?.contains(kind) != false {
                let keys = try writer.replicationCommand(pass) { try $0.pendingKeys(kind) }
                if kind == .programs { copies = keys.filter(\.isDeviceCopy) }
                try await push(kind, keys: keys, pass, writer, &result)
            }
            // Match web's isNewDeviceCopy. Publish a new program only after
            // its contents, so a peer cannot plan from a partial upload.
            // Copies added during the round must wait for their own turn.
            if !copies.isEmpty {
                try await push(.programs, keys: copies, pass, writer, &result, publishingCopies: true)
            }
        }
        try await pull(kinds, pass, writer, &result, settlement: settlement)
        return result
    }

    private func send(_ request: RecordValue, _ pass: ReplicationPass, _ writer: isolated WorkoutStore,
                      limit: Int, loading: FirstLoad? = nil) async throws -> [RecordValue] {
        let bytes = try request.jsonData()
        // Check scope at dispatch too. No database transaction crosses the await.
        let response = try await dispatch(bytes, pass, writer, loading)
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

    private func push(_ kind: RecordKind, keys: [RecordKey], _ pass: ReplicationPass,
                      _ writer: isolated WorkoutStore, _ result: inout Replicated,
                      publishingCopies: Bool = false) async throws {
        var batches = stride(from: 0, to: keys.count, by: Self.pushLimit).map {
            Array(keys[$0..<min($0 + Self.pushLimit, keys.count)])
        }
        batches.reverse()
        var rechecked = false
        while let batch = batches.popLast() {
            let (sent, cursor) = try writer.replicationCommand(pass) { tx in
                let rows = try batch.compactMap { id -> Sent? in
                    guard let row = try tx.record(kind, key: id), let pending = row.pending else { return nil }
                    let data = try RecordValue(json: Data(row.payload.utf8))
                    guard data.id == id else { throw StoreError.invalidRecord }
                    if kind == .programs {
                        let newCopy = id.isDeviceCopy && data.has("createdAt") && data["createdAt"] == data["updatedAt"]
                        guard newCopy == publishingCopies else { return nil }
                    }
                    if kind == .setLogs, try tx.waitingForReturnedPlan(data) { return nil }
                    return Sent(data: data, pending: pending)
                }
                return try (rows, tx.cursor(pass.set))
            }
            guard !sent.isEmpty else { continue }
            let request: RecordValue = ["rpc": .string(pass.set.rpc), "rows": .array(sent.map { $0.request(kind) })]
            let reply: [RecordValue]
            do {
                reply = try await send(request, pass, writer, limit: sent.count)
            } catch SessionError.denied {
                // The server refuses the whole push when this role may not
                // write one of its rows. Find that row and keep it on this
                // phone as refused, so everything else still goes up.
                if !rechecked { try await recheck(pass, writer) }
                rechecked = true
                if sent.count > 1 {
                    let ids = sent.map { $0.data.id }
                    batches.append(Array(ids[(ids.count / 2)...]))
                    batches.append(Array(ids[..<(ids.count / 2)]))
                    continue
                }
                reply = [["kind": .string(kind.rawValue), "id": sent[0].data["id"], "rev": 0,
                          "refused": "not allowed for this role"]]
            }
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
                        try tx.acceptRemote(kind, data: winner, replacing: current)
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
                      first: FirstLoad? = nil, settlement: Settlement?) async throws {
        let set = pass.set
        var saved = try writer.replicationCommand(pass, loading: first) { try $0.cursor(set) }
        var cursor = SyncCursor.start(saved, kinds: kinds)
        while true {
            let previous = saved, start = cursor
            let request: RecordValue = [
                "table": .string(set.table), "after": .integer(start.revision),
                "limit": .integer(Int64(Self.pullLimit)), "kinds": .strings(kinds.map(\.rawValue)),
            ]
            let rows = try await send(request, pass, writer, limit: Self.pullLimit, loading: first)
            let page = try PullPage(rows, start: start)
            let changes = try writer.replicationCommand(pass, loading: first) { tx in
                guard try tx.cursor(set) == previous else { throw ReplicationError.staleCursor }
                let changes = try page.apply(tx, catchUp: start.catchUp, loading: first)
                if previous != page.cursor {
                    try tx.setCursor(set, revision: page.cursor.revision, knownKinds: kinds, catchUp: page.cursor.catchUp)
                }
                if rows.isEmpty, let settlement {
                    if first?.staged == true {
                        let incoming = try tx.reconcileStagedGoals(
                            writable: settlement.mayWritePlans && !settlement.client,
                            mayCopy: settlement.mayCopy,
                            resolution: settlement.resolution, stamp: settlement.stamp)
                        try tx.mergeStaged { kind, data in
                            if kind == .setPlans, incoming.contains(data.id) {
                                try tx.acceptRemote(kind, data: data, replacing: tx.record(kind, key: data.id))
                            } else {
                                _ = try PullPage.merge(tx, kind, data)
                            }
                        }
                    }
                    try tx.settlePull(mayWritePlans: settlement.mayWritePlans, stamp: settlement.stamp)
                    if first?.staged == true { try tx.verifyGoals(settlement.resolution) }
                }
                return changes
            }
            if settlement == nil {
                result.pulled += changes.count
                result.changed += changes
            }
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
