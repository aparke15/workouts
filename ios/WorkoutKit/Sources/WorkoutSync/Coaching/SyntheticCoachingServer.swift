#if DEBUG
import Foundation
import os
import WorkoutDomain
import WorkoutStore

/// Opens once. Waiters resume when it opens, or at once if it already has.
public final class SyntheticGate: Sendable {
    private struct State: Sendable {
        var open = false
        var waiters = [CheckedContinuation<Void, Never>]()
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func open() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.open = true
            defer { s.waiters = [] }
            return s.waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    public func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { s -> Bool in
                if s.open { return true }
                s.waiters.append(c)
                return false
            }
            if ready { c.resume() }
        }
    }
}

/// A reply held after the server applied the request: `arrived` opens when
/// it is waiting, and it returns once `release` opens. No sleeps or polling.
public struct SyntheticHold: Sendable {
    public let arrived = SyntheticGate()
    public let release = SyntheticGate()
}

/// An offline model of the coaching server rules (supabase/schema.sql):
/// memberships, invite codes, roles on push, sharing and the replication
/// wire. DEBUG only, deterministic, synthetic identities only.
public final class SyntheticCoachingServer: Sendable {
    struct Stored: Sendable {
        var kind: RecordKind
        var data: RecordValue
        var rev: Int64
    }

    struct Space: Sendable {
        let id: String
        var name: String
        let personal: Bool
        let trainer: String
        var client: String?
        var code: String?
        var expires: Int64?
        var used = false
        /// Each person's current stay. A client who joins again gets a new one.
        let trainerStay = UUID()
        var clientStay = UUID()

        func stay(_ role: CoachingRole) -> UUID { role == .trainer ? trainerStay : clientStay }
    }

    struct World: Sendable {
        var accounts = [String: (email: String, type: AccountType?)]()
        var order = [String]()
        var spaces = [String: Space]()
        var rows = [String: [String: Stored]]()
        var accountRows = [String: [String: Stored]]()
        var bodyShares = Set<String>()
        var checkInShares = Set<String>()
        var rev: Int64 = 0
        var serial = 0
        var online = true
        var holds = [String: SyntheticHold]()
        var nextPushFailure: String?
        var nextLostReply: String?
        var requests = [String]()
        var wrongCodes = [String: Int]()
    }

    private let world = OSAllocatedUnfairLock(initialState: World())
    private let now: @Sendable () -> Int64

    public init(now: @escaping @Sendable () -> Int64) { self.now = now }

    static func key(_ kind: RecordKind, _ id: RecordKey) -> String {
        kind.rawValue + ":" + id.units.map(String.init).joined(separator: ",")
    }

    static func share(_ account: String, _ space: String) -> String { account + "\u{1}" + space }

    // MARK: Seeding and inspection

    public func addAccount(_ id: String, email: String, type: AccountType?) {
        world.withLock { $0.accounts[id] = (email, type) }
    }

    public func addSpace(_ id: String, name: String, trainer: String, client: String? = nil, personal: Bool = false,
                         code: String? = nil, expiresAt: Int64? = nil) {
        world.withLock { w in
            if w.spaces[id] == nil { w.order.append(id) }
            w.spaces[id] = Space(id: id, name: name, personal: personal, trainer: trainer, client: client,
                                 code: personal ? nil : code, expires: expiresAt, used: client != nil)
        }
    }

    public func seed(_ space: String, _ kind: RecordKind, _ row: RecordValue) {
        precondition(kind.set == .space && kind.isValid(row), "synthetic seed must be a valid space record")
        world.withLock { w in
            w.rev += 1
            w.rows[space, default: [:]][Self.key(kind, row.id)] = Stored(kind: kind, data: row, rev: w.rev)
        }
    }

    public func seedAccount(_ account: String, _ kind: RecordKind, _ row: RecordValue) {
        precondition(kind.set == .account && kind.isValid(row), "synthetic seed must be a valid account record")
        world.withLock { w in
            w.rev += 1
            w.accountRows[account, default: [:]][Self.key(kind, row.id)] = Stored(kind: kind, data: row, rev: w.rev)
        }
    }

    public func setShares(_ account: String, space: String, body: Bool? = nil, checkIns: Bool? = nil) {
        world.withLock { w in
            let k = Self.share(account, space)
            if let body { if body { w.bodyShares.insert(k) } else { w.bodyShares.remove(k) } }
            if let checkIns { if checkIns { w.checkInShares.insert(k) } else { w.checkInShares.remove(k) } }
        }
    }

    public func setOnline(_ online: Bool) { world.withLock { $0.online = online } }

    /// Fail one assignment before it can write, regardless of the order of concurrent pushes.
    public func failNextPush(in space: String) {
        world.withLock { $0.nextPushFailure = space }
    }

    /// Apply the next assignment push to this space, then lose the reply.
    public func loseNextPushReply(in space: String) {
        world.withLock { $0.nextLostReply = space }
    }

    /// The next call of `operation` is applied, then its reply waits for `release`.
    public func hold(_ operation: String) -> SyntheticHold {
        let hold = SyntheticHold()
        world.withLock { $0.holds[operation] = hold }
        return hold
    }

    /// Operation names in order, never payloads.
    public var requests: [String] { world.withLock { $0.requests } }

    public func rows(_ space: String, _ kind: RecordKind) -> [RecordValue] {
        world.withLock { w in
            (w.rows[space] ?? [:]).values.filter { $0.kind == kind }.sorted { $0.rev < $1.rev }.map(\.data)
        }
    }

    public func accountRows(_ account: String, _ kind: RecordKind) -> [RecordValue] {
        world.withLock { w in
            (w.accountRows[account] ?? [:]).values.filter { $0.kind == kind }.sorted { $0.rev < $1.rev }.map(\.data)
        }
    }

    public func client(of space: String) -> String? { world.withLock { $0.spaces[space]?.client } }
    public func exists(_ space: String) -> Bool { world.withLock { $0.spaces[space] != nil } }
    public func inviteCode(_ space: String) -> String? { world.withLock { $0.spaces[space]?.code } }

    public func transport(for account: String, valid: @escaping @Sendable () -> Bool = { true }) -> SyntheticCoachingTransport {
        SyntheticCoachingTransport(server: self, account: account, valid: valid)
    }

    // MARK: Rules

    private static func role(_ space: Space, _ account: String) -> CoachingRole? {
        if space.trainer == account { return .trainer }
        if space.client == account { return .client }
        return nil
    }

    static func view(_ space: Space, for account: String, _ w: World) -> CoachingSpace? {
        guard let role = role(space, account) else { return nil }
        return CoachingSpace(id: space.id, name: space.name, inviteCode: role == .trainer ? space.code : nil,
                             inviteExpiresAt: role == .trainer ? space.expires : nil, role: role,
                             personal: space.personal,
                             trainerEmail: role == .client ? w.accounts[space.trainer]?.email : nil,
                             members: space.client == nil ? 1 : 2, membership: space.stay(role))
    }

    func memberships(of account: String) throws -> [CoachingSpace] {
        try world.withLock { w in
            guard w.online else { throw CoachingError.offline }
            return w.order.compactMap { w.spaces[$0] }.compactMap { Self.view($0, for: account, w) }
        }
    }

    func accountType(of account: String) -> AccountType? { world.withLock { $0.accounts[account]?.type ?? nil } }

    /// Apply a request under the lock, then hold its reply if asked.
    func perform<T: Sendable>(_ operation: String, _ body: (inout World) throws -> T) async throws -> T {
        let (result, hold) = try world.withLockUnchecked { w -> (T, SyntheticHold?) in
            w.requests.append(operation)
            guard w.online else { throw CoachingError.offline }
            let value = try body(&w)
            return (value, w.holds.removeValue(forKey: operation))
        }
        if let hold {
            hold.arrived.open()
            await hold.release.wait()
        }
        return result
    }

    private func newCode(_ w: inout World) -> String {
        w.serial += 1
        let digits = String(w.serial)
        return String(repeating: "0", count: max(0, 12 - digits.count)) + digits + "c0de"
    }

    func createClientSpace(_ name: String, as account: String, _ w: inout World) throws -> CoachingSpace {
        guard w.accounts[account]?.type == .trainer else { throw CoachingError.notAllowed }
        w.serial += 1
        let id = "space-\(w.serial)"
        let code = newCode(&w)
        w.order.append(id)
        w.spaces[id] = Space(id: id, name: name, personal: false, trainer: account, code: code,
                             expires: now() + 7 * CoachingCalendar.dayMs)
        return Self.view(w.spaces[id]!, for: account, w)!
    }

    func join(_ code: String, as account: String, _ w: inout World) throws -> CoachingSpace {
        let attempts = w.wrongCodes[account] ?? 0
        guard attempts < 10 else { throw CoachingError.tooManyCodes }
        let normalized = InviteCode.normalized(code)
        guard normalized.utf8.count == InviteCode.length,
              let id = w.order.first(where: { w.spaces[$0]?.code == normalized && w.spaces[$0]?.personal == false }),
              var space = w.spaces[id] else {
            w.wrongCodes[account] = attempts + 1
            throw CoachingError.invalidCode
        }
        if let expires = space.expires, expires <= now() { throw CoachingError.expiredCode }
        guard !space.used, space.client == nil else { throw CoachingError.usedCode }
        guard space.trainer != account else { throw CoachingError.denied }
        space.client = account
        space.clientStay = UUID()
        space.used = true
        w.spaces[id] = space
        return Self.view(space, for: account, w)!
    }

    func trainerSpace(_ id: String, _ account: String, _ w: World) throws -> Space {
        guard let space = w.spaces[id], space.trainer == account, !space.personal else { throw CoachingError.denied }
        return space
    }

    func renew(_ id: String, as account: String, _ w: inout World) throws -> CoachingSpace {
        var space = try trainerSpace(id, account, w)
        space.code = newCode(&w)
        space.expires = now() + 7 * CoachingCalendar.dayMs
        space.used = space.client != nil
        w.spaces[id] = space
        return Self.view(space, for: account, w)!
    }

    /// The client goes; their shares to this trainer end with the membership.
    private func detach(_ id: String, _ w: inout World) {
        guard var space = w.spaces[id] else { return }
        if let client = space.client {
            w.bodyShares.remove(Self.share(client, id))
            w.checkInShares.remove(Self.share(client, id))
        }
        space.client = nil
        space.used = false
        space.code = newCode(&w)
        space.expires = now() + 7 * CoachingCalendar.dayMs
        w.spaces[id] = space
    }

    func remove(_ id: String, as account: String, _ w: inout World) throws -> CoachingSpace {
        _ = try trainerSpace(id, account, w)
        detach(id, &w)
        return Self.view(w.spaces[id]!, for: account, w)!
    }

    func leave(_ id: String, as account: String, _ w: inout World) -> Bool {
        guard w.spaces[id]?.client == account else { return false }
        detach(id, &w)
        return true
    }

    func delete(_ id: String, as account: String, _ w: inout World) -> Bool {
        guard (try? trainerSpace(id, account, w)) != nil, let space = w.spaces[id] else { return false }
        if let client = space.client {
            w.bodyShares.remove(Self.share(client, id))
            w.checkInShares.remove(Self.share(client, id))
        }
        w.spaces[id] = nil
        w.order.removeAll { $0 == id }
        w.rows[id] = nil
        return true
    }

    func records(_ id: String, kinds: [RecordKind], since: Int64?, as account: String, _ w: World) throws -> [CoachingRow] {
        guard let space = w.spaces[id], Self.role(space, account) != nil else { throw CoachingError.denied }
        return (w.rows[id] ?? [:]).values.sorted { $0.rev < $1.rev }.filter { row in
            guard kinds.contains(row.kind) else { return false }
            guard let since else { return true }
            return (row.data["updatedAt"].number ?? 0) > Double(since)
        }.map { CoachingRow(kind: $0.kind, data: $0.data) }
    }

    func body(_ id: String, as account: String, _ w: World) throws -> [CoachingRow] {
        let space = try trainerSpace(id, account, w)
        guard let client = space.client, w.bodyShares.contains(Self.share(client, id)) else { return [] }
        return (w.accountRows[client] ?? [:]).values.sorted { $0.rev < $1.rev }
            .filter { $0.kind == .bodyEntries }.map { CoachingRow(kind: .bodyEntries, data: $0.data) }
    }

    func checkIns(since week: String, as account: String, _ w: World) -> [SharedCheckIn] {
        var out = [SharedCheckIn]()
        for id in w.order {
            guard let space = w.spaces[id], space.trainer == account, !space.personal, let client = space.client,
                  w.checkInShares.contains(Self.share(client, id)) else { continue }
            let rows = (w.accountRows[client] ?? [:]).values.sorted { $0.rev < $1.rev }.filter {
                $0.kind == .checkIns && ($0.data["weekStart"].text ?? "") >= week
            }
            if rows.isEmpty { out.append(SharedCheckIn(space: id, row: nil)) }
            out += rows.map { SharedCheckIn(space: id, row: $0.data) }
        }
        return out
    }

    /// push_records: members only, by role, newer wins. Returns a verdict per row.
    func push(_ id: String, _ rows: [AssignmentRow], as account: String, _ w: inout World) throws -> [PushVerdict] {
        guard let space = w.spaces[id], let role = Self.role(space, account) else { throw CoachingError.denied }
        if w.nextPushFailure == id {
            w.nextPushFailure = nil
            throw CoachingError.unavailable
        }
        return rows.map { item in
            guard item.kind.set == .space, item.kind.isValid(item.row) else { return .refused(item.kind) }
            let allowed = role == .client ? item.kind.clientWritable
                : (space.personal ? item.kind != .noteReplies : item.kind.trainerWritable)
            guard allowed else { return .refused(item.kind) }
            let k = Self.key(item.kind, item.row.id)
            if let old = w.rows[id]?[k], (old.data["updatedAt"].number ?? 0) > (item.row["updatedAt"].number ?? 0) {
                return .accepted
            }
            w.rev += 1
            w.rows[id, default: [:]][k] = Stored(kind: item.kind, data: item.row, rev: w.rev)
            return .accepted
        }
    }

    func setShare(_ id: String, on: Bool, checkIns: Bool, as account: String, _ w: inout World) throws {
        guard w.spaces[id]?.client == account else { throw CoachingError.denied }
        let k = Self.share(account, id)
        if checkIns {
            if on { w.checkInShares.insert(k) } else { w.checkInShares.remove(k) }
        } else {
            if on { w.bodyShares.insert(k) } else { w.bodyShares.remove(k) }
        }
    }

    func shares(of account: String, _ w: World) -> CoachingShares {
        let mine = w.order.filter { w.spaces[$0]?.client == account }
        return CoachingShares(body: Set(mine.filter { w.bodyShares.contains(Self.share(account, $0)) }),
                              checkIns: Set(mine.filter { w.checkInShares.contains(Self.share(account, $0)) }))
    }

    // MARK: Replication wire (S1 shapes) for the real SyncLifecycle

    func replicate(_ set: RecordSet, _ bytes: Data, space id: String, as account: String,
                   _ w: inout World) throws -> Data {
        let request = try RecordValue(json: bytes)
        if set == .space {
            guard let space = w.spaces[id], Self.role(space, account) != nil else { throw SessionError.unauthorized }
        }
        if let rows = request["rows"].elements {
            var reply = [RecordValue]()
            let role = set == .space ? w.spaces[id].flatMap { Self.role($0, account) } : nil
            let personal = w.spaces[id]?.personal ?? false
            // push_records refuses the whole push when a client sends a new program.
            if role == .client, rows.contains(where: { row in
                guard row["kind"].text == RecordKind.programs.rawValue, let key = row["id"].key,
                      key != SlotID.oneOffs else { return false }
                return w.rows[id]?[Self.key(.programs, key)] == nil
            }) { throw SessionError.denied }
            for row in rows {
                guard let kind = row["kind"].text.flatMap(RecordKind.init(rawValue:)), kind.set == set else {
                    throw ReplicationError.invalidResponse
                }
                let data = row["data"]
                let allowed: Bool
                switch role {
                case .client?: allowed = kind.clientWritable
                case .trainer?: allowed = personal ? kind != .noteReplies : kind.trainerWritable
                case nil: allowed = true
                }
                guard allowed, kind.isValid(data) else {
                    reply.append(["kind": .string(kind.rawValue), "id": row["id"], "rev": 0,
                                  "refused": .string(allowed ? "invalid" : "not allowed for this role")])
                    continue
                }
                let k = Self.key(kind, data.id)
                let old = set == .space ? w.rows[id]?[k] : w.accountRows[account]?[k]
                if let old, (old.data["updatedAt"].number ?? 0) > (data["updatedAt"].number ?? 0) {
                    reply.append(["kind": .string(kind.rawValue), "id": data["id"], "rev": .integer(old.rev),
                                  "data": old.data, "updated_at": old.data["updatedAt"], "refused": .null])
                    continue
                }
                w.rev += 1
                let stored = Stored(kind: kind, data: data, rev: w.rev)
                if set == .space { w.rows[id, default: [:]][k] = stored } else { w.accountRows[account, default: [:]][k] = stored }
            }
            return try RecordValue.array(reply).jsonData()
        }
        let after = Int64(request["after"].int ?? 0)
        let limit = request["limit"].int ?? 1000
        let kinds = Set((request["kinds"].elements ?? []).compactMap { $0.text.flatMap(RecordKind.init(rawValue:)) })
        let source = set == .space ? (w.rows[id] ?? [:]) : (w.accountRows[account] ?? [:])
        let page = source.values.filter { $0.rev > after && kinds.contains($0.kind) }
            .sorted { $0.rev < $1.rev }.prefix(limit)
        let rows: [RecordValue] = page.map {
            ["rev": .integer($0.rev), "kind": .string($0.kind.rawValue), "id": $0.data["id"],
             "updated_at": $0.data["updatedAt"], "data": $0.data]
        }
        return try RecordValue.array(rows).jsonData()
    }

    func lifecycleReply(_ request: LifecycleRequest, binding: SyncBinding) async throws -> LifecycleResponse {
        guard case .account(let account) = binding.space.owner else { throw SessionError.unauthorized }
        let space = binding.space.id
        switch request {
        case .membership:
            return try await perform("membership") { w in
                .membership(w.order.compactMap { w.spaces[$0] }.compactMap { s -> Membership? in
                    guard let role = Self.role(s, account) else { return nil }
                    let kind: SpaceRole = s.personal ? .personal : (role == CoachingRole.trainer ? .trainer : .client)
                    return Membership(s.id, kind, membership: s.stay(role))
                })
            }
        case .records(let set, let bytes):
            return try await perform("records") { w in .records(try self.replicate(set, bytes, space: space, as: account, &w)) }
        case .depart(let decision):
            return try await perform("depart") { w in
                let accepted: Bool
                guard let stay = w.spaces[space].flatMap({ s in Self.role(s, account).map(s.stay) }),
                      stay == decision.membership else { return .decision(decision, accepted: false) }
                switch decision.action {
                case .leave: accepted = self.leave(space, as: account, &w)
                case .deleteSpace: accepted = self.delete(space, as: account, &w)
                case .deleteAccount: accepted = false
                }
                return .decision(decision, accepted: accepted)
            }
        }
    }
}

/// CoachingTransport for one synthetic identity.
public struct SyntheticCoachingTransport: CoachingTransport {
    let server: SyntheticCoachingServer
    let account: String
    let valid: @Sendable () -> Bool

    private func run<T: Sendable>(_ operation: String, _ body: (inout SyntheticCoachingServer.World) throws -> T) async throws -> T {
        guard valid() else { throw CoachingError.locked }
        return try await server.perform(operation, body)
    }

    public func mySpaces() async throws -> [CoachingSpace] {
        try await run("mySpaces") { [account] w in
            w.order.compactMap { w.spaces[$0] }.compactMap { SyntheticCoachingServer.view($0, for: account, w) }
        }
    }

    public func shares() async throws -> CoachingShares {
        try await run("shares") { [server, account] w in server.shares(of: account, w) }
    }

    public func setAccountType(_ type: AccountType) async throws -> AccountType? {
        try await run("setAccountType") { [account] w in
            guard let existing = w.accounts[account] else { throw CoachingError.denied }
            if existing.type == nil { w.accounts[account] = (existing.email, type) }
            return w.accounts[account]?.type ?? nil
        }
    }

    public func createClientSpace(name: String) async throws -> CoachingSpace {
        try await run("createClientSpace") { [server, account] w in try server.createClientSpace(name, as: account, &w) }
    }

    public func joinSpace(code: String) async throws -> CoachingSpace {
        try await run("joinSpace") { [server, account] w in try server.join(code, as: account, &w) }
    }

    public func newInviteCode(space: String) async throws -> CoachingSpace {
        try await run("newInviteCode") { [server, account] w in try server.renew(space, as: account, &w) }
    }

    public func removeClient(space: String) async throws -> CoachingSpace {
        try await run("removeClient") { [server, account] w in try server.remove(space, as: account, &w) }
    }

    public func spaceRecords(space: String, kinds: [RecordKind], since: Int64?) async throws -> [CoachingRow] {
        try await run("spaceRecords") { [server, account] w in try server.records(space, kinds: kinds, since: since, as: account, w) }
    }

    public func sharedBodyEntries(space: String) async throws -> [CoachingRow] {
        try await run("sharedBodyEntries") { [server, account] w in try server.body(space, as: account, w) }
    }

    public func sharedCheckIns(since weekStart: String) async throws -> [SharedCheckIn] {
        try await run("sharedCheckIns") { [server, account] w in server.checkIns(since: weekStart, as: account, w) }
    }

    public func push(space: String, rows: [AssignmentRow]) async throws -> [PushVerdict] {
        let (verdicts, lost) = try await run("push") { [server, account] w in
            let verdicts = try server.push(space, rows, as: account, &w)
            let lost = w.nextLostReply == space
            if lost { w.nextLostReply = nil }
            return (verdicts, lost)
        }
        if lost { throw CoachingError.offline }
        return verdicts
    }

    public func setBodyShare(space: String, on: Bool) async throws {
        try await run("setBodyShare") { [server, account] w in try server.setShare(space, on: on, checkIns: false, as: account, &w) }
    }

    public func setCheckInShare(space: String, on: Bool) async throws {
        try await run("setCheckInShare") { [server, account] w in try server.setShare(space, on: on, checkIns: true, as: account, &w) }
    }
}

/// The replication side for SyncLifecycle, bound to one binding. Requests
/// are handed to the synthetic server when the reply is awaited.
struct SyntheticLifecycleTransport: LifecycleTransport {
    let server: SyntheticCoachingServer
    let binding: SyncBinding
    let valid: @Sendable () -> Bool

    func prepare() async throws -> PreparedTransport {
        guard valid() else { throw SessionError.expired }
        return PreparedTransport(binding: binding) { [server, binding, valid] request in
            guard valid() else { throw SessionError.expired }
            return { try await server.lifecycleReply(request, binding: binding) }
        }
    }
}
#endif
