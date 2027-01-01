#if DEBUG
import Foundation
import WorkoutDomain
import WorkoutStore

/// The coaching calls on the signed-in synthetic server, with the reply
/// shapes PostgREST sends. It models the rules in supabase/schema.sql that
/// coaching relies on: who trains whom, one client per code, and sharing
/// that only the client controls. Debug builds only.
extension SyntheticAccountServer {
    /// Apply the next call of this operation, then keep its reply until `release` opens.
    func hold(_ operation: CoachingOperation) -> SyntheticHold { hold(operation.rawValue) }

    func hold(_ operation: String) -> SyntheticHold {
        let hold = SyntheticHold()
        holds.withLock { $0[operation] = hold }
        return hold
    }

    public func inviteCode(_ space: String) -> String? { mutate { $0.places?[space]?.code } }

    /// The code stops working, as it does two weeks after it was made.
    public func expireInvite(_ space: String) {
        let past = now() - 1
        mutate { (current: inout State) -> Void in current.places?[space]?.expires = past }
    }

    package func scoped(_ request: ScopedRequest, for binding: SyncBinding, access: String) async throws -> Data {
        let library = LibraryOperation(rawValue: request.operation), operation = CoachingOperation(rawValue: request.operation)
        guard library != nil || operation != nil else { throw SessionError.unavailable }
        let body = try RecordValue(json: request.body)
        let reply = try mutate(request.operation) { current -> RecordValue in
            try requireOnline(current)
            let account = try owner(access, binding, current)
            if let library { return self.library(library, body, account, &current) }
            guard let operation else { throw SessionError.unavailable }
            return try answer(operation, body, account, &current)
        }
        if let hold = holds.withLock({ $0.removeValue(forKey: request.operation) }) {
            hold.arrived.open()
            await hold.release.wait()
        }
        return try reply.jsonData()
    }

    private func answer(_ operation: CoachingOperation, _ body: RecordValue, _ account: String,
                        _ current: inout State) throws -> RecordValue {
        let space = body["space"].text ?? ""
        switch operation {
        case .spaces:
            let state = current
            return .array((state.memberships[account] ?? []).map { row($0, state) })
        case .createClient:
            guard current.accountTypes[account] == AccountType.trainer.rawValue else { throw SessionError.denied }
            let id = "space-made-\(Self.next(&current))"
            var places = current.places ?? [:]
            places[id] = Place(name: body["name"].text ?? "", trainer: Self.email(account), members: 1)
            current.places = places
            current.memberships[account, default: []].append(Member(id: id, role: "trainer"))
            return renewed(id, &current)
        case .join:
            return join(body["code"].text ?? "", account, &current)
        case .newInviteCode:
            try Self.requireTrainer(account, space, current)
            return renewed(space, &current)
        case .removeClient:
            try Self.requireTrainer(account, space, current)
            return detach(space, &current)
        case .bodyShares, .checkInShares:
            let what = operation == .bodyShares ? "weight" : "check_ins", state = current
            let mine = (state.memberships[account] ?? []).filter { $0.role == "client" }.map(\.id)
            return .strings(mine.filter { Self.shares(what, account, $0, state) })
        case .setBodyShare, .setCheckInShare:
            guard Self.role(account, space, current) == "client" else { throw SessionError.denied }
            let share = Self.share(operation == .setBodyShare ? "weight" : "check_ins", account, space)
            var shares = (current.shares ?? []).filter { $0 != share }
            if body["on"] == true { shares.append(share) }
            current.shares = shares
            return .null
        case .sharedBodyEntries:
            try Self.requireTrainer(account, space, current)
            guard let client = Self.client(of: space, current), Self.shares("weight", client, space, current)
            else { return .array([]) }
            return .array(Self.accountRows(client, .bodyEntries, current).map { row -> RecordValue in
                ["id": row["id"], "data": row]
            })
        case .sharedCheckIns:
            return .array(Self.checkIns(account, since: body["since"].text ?? "", current))
        case .records:
            if current.expireRecords == true { throw SessionError.expired }
            // Row security hides another account's space instead of refusing it.
            guard Self.role(account, space, current) != nil else { return .array([]) }
            return .array(Self.records(space, body, current))
        case .push:
            // Only a trainer assigns. A client's own edits go through sync.
            try Self.requireTrainer(account, space, current)
            return .array(Self.store(body["rows"].elements ?? [], .space, owner: "", space: space, &current) { kind in
                RecordKind(rawValue: kind)?.trainerWritable == true ? nil : "not allowed for this role"
            })
        }
    }

    // MARK: rules

    private static func email(_ account: String) -> String {
        String(account.dropFirst("synthetic-".count)) + "@example.invalid"
    }

    private static func role(_ account: String, _ space: String, _ state: State) -> String? {
        state.memberships[account]?.first { $0.id == space }?.role
    }

    private static func requireTrainer(_ account: String, _ space: String, _ state: State) throws {
        guard role(account, space, state) == "trainer" else { throw SessionError.denied }
    }

    private static func client(of space: String, _ state: State) -> String? {
        state.memberships.first { entry in entry.value.contains { $0.id == space && $0.role == "client" } }?.key
    }

    private static func share(_ what: String, _ account: String, _ space: String) -> String {
        what + "|" + account + "|" + space
    }

    private static func shares(_ what: String, _ account: String, _ space: String, _ state: State) -> Bool {
        state.shares?.contains(share(what, account, space)) == true
    }

    private static func accountRows(_ account: String, _ kind: RecordKind, _ state: State) -> [RecordValue] {
        state.rows.filter { $0.set == "account" && $0.owner == account && $0.kind == kind.rawValue }
            .compactMap { try? RecordValue(json: Data($0.data.utf8)) }
            .filter { $0["deletedAt"] == .null }
    }

    /// Every sharing client's check-ins. One who shares but has none comes back once, empty.
    private static func checkIns(_ trainer: String, since: String, _ state: State) -> [RecordValue] {
        var out = [RecordValue]()
        for place in state.memberships[trainer] ?? [] where place.role == "trainer" {
            guard let client = client(of: place.id, state), shares("check_ins", client, place.id, state) else { continue }
            let rows = accountRows(client, .checkIns, state).filter { ($0["weekStart"].text ?? "") >= since }
            if rows.isEmpty { out.append(["space_id": .string(place.id), "id": .null, "data": .null]) }
            for row in rows { out.append(["space_id": .string(place.id), "id": row["id"], "data": row]) }
        }
        return out
    }

    private static func records(_ space: String, _ body: RecordValue, _ state: State) -> [RecordValue] {
        let kinds = Set(body["kinds"].elements?.compactMap(\.text) ?? [])
        let after = Int64(body["after"].int ?? 0), since = body["since"].number
        let stored = state.rows
            .filter { $0.set == "space" && $0.space == space && $0.rev > after && kinds.contains($0.kind) }
            .sorted { $0.rev < $1.rev }
        var out = [RecordValue]()
        for row in stored where out.count < SessionCoachingTransport.page {
            guard let data = try? RecordValue(json: Data(row.data.utf8)) else { continue }
            if let since, (data["updatedAt"].number ?? 0) <= since { continue }
            out.append(["kind": .string(row.kind), "id": .string(row.id), "data": data,
                        "updated_at": data["updatedAt"], "rev": .integer(row.rev)])
        }
        return out
    }

    private static func next(_ state: inout State) -> Int {
        let value = (state.serial ?? 0) + 1
        state.serial = value
        return value
    }

    /// A fresh code for two weeks, and the trainer's view of the space.
    private func renewed(_ space: String, _ current: inout State) -> RecordValue {
        let serial = String(Self.next(&current))
        current.places?[space]?.code = "made" + String(repeating: "0", count: max(0, 12 - serial.count)) + serial
        current.places?[space]?.expires = now() + 14 * CoachingCalendar.dayMs
        let trainer = current.memberships.values.joined().first { $0.id == space && $0.role == "trainer" }
        return .array([row(trainer ?? Member(id: space, role: "trainer"), current)])
    }

    /// The client is out, by either person's choice. A new code replaces the
    /// one they joined with, so it can't let them back in.
    @discardableResult
    private func detach(_ space: String, _ current: inout State) -> RecordValue {
        current.memberships = current.memberships.mapValues { list in
            list.filter { $0.id != space || $0.role != "client" }
        }
        current.shares = current.shares?.filter { !$0.hasSuffix("|" + space) }
        current.places?[space]?.members = 1
        return renewed(space, &current)
    }

    /// depart_space: a repeated operation gets its first answer, and so does
    /// another phone ending the same stay. Nothing ends a later stay.
    func depart(_ departure: PendingDeparture, account: String, space: String, _ current: inout State) throws -> Bool {
        guard options.departures, let stay = departure.membership, departure.action != .deleteAccount
        else { throw SessionError.unavailable }
        let action = departure.action.rawValue, key = account + "|" + departure.request.uuidString
        let asked = Departed(account: account, action: action, space: space, stay: stay)
        if let saved = current.departed?[key] { return saved == asked }
        if current.departed?.values.contains(asked) == true { return true }
        guard let mine = current.memberships[account]?.first(where: { $0.id == space }), mine.stay == stay,
              mine.role == (departure.action == .leave ? "client" : "trainer") else { return false }
        if departure.action == .leave {
            detach(space, &current)
        } else {
            current.memberships = current.memberships.mapValues { list in list.filter { $0.id != space } }
            current.shares = current.shares?.filter { !$0.hasSuffix("|" + space) }
            current.places?[space] = nil
            current.rows.removeAll { $0.set == "space" && $0.space == space }
            current.deletedSpaces = (current.deletedSpaces ?? []) + [space]
        }
        current.departed = (current.departed ?? [:]).merging([key: asked]) { old, _ in old }
        return true
    }

    private func join(_ code: String, _ account: String, _ current: inout State) -> RecordValue {
        let wrong = current.wrongCodes?[account] ?? 0
        guard wrong < 10 else { return CoachingRefusal.limit.reply }
        let typed = InviteCode.normalized(code)
        guard let (id, place) = current.places?.first(where: { $0.value.code == typed }) else {
            var counts = current.wrongCodes ?? [:]
            counts[account] = wrong + 1
            current.wrongCodes = counts
            return .array([])
        }
        if let mine = current.memberships[account]?.first(where: { $0.id == id }) { return .array([row(mine, current)]) }
        if let expires = place.expires, expires < now() { return CoachingRefusal.expired.reply }
        guard place.members < 2 else { return CoachingRefusal.used.reply }
        let member = Member(id: id, role: "client")
        current.memberships[account, default: []].append(member)
        current.places?[id]?.members = 2
        return .array([row(member, current)])
    }

    /// One my_spaces row. Only the trainer of a client's space gets its code.
    private func row(_ member: Member, _ state: State) -> RecordValue {
        let place = state.places?[member.id]
        var fields: RecordValue.Fields = [
            "id": .string(member.id), "name": .string(place?.name ?? "my programs"), "invite_code": .null,
            "invite_expires_at": .null, "personal": .bool(member.role == "personal"), "trainer_email": .null,
            "role": .string(member.role == "client" ? "client" : "trainer"),
            "members": .integer(Int64(place?.members ?? 1)),
        ]
        if options.departures, let stay = member.stay { fields["membership"] = .string(stay.uuidString.lowercased()) }
        if let place { fields["trainer_email"] = .string(place.trainer) }
        if member.role == "trainer", let code = place?.code {
            fields["invite_code"] = .string(code)
            if let expires = place?.expires {
                let format = ISO8601DateFormatter()
                format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                fields["invite_expires_at"] = .string(format.string(from: Date(timeIntervalSince1970: Double(expires) / 1_000)))
            }
        }
        return .object(fields)
    }
}
#endif
