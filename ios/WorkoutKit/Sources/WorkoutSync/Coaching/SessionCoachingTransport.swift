import Foundation
import WorkoutDomain
import WorkoutStore

/// The server calls coaching may make. The raw values name ScopedRequests.
/// An adapter maps each one to a call the web client already makes
/// (src/sync/supabase.ts) and refuses every other name.
///
/// Leaving, deleting and the account type are not here: they go through
/// AccountService.
enum CoachingOperation: String, CaseIterable, Sendable {
    case spaces = "coaching.spaces"
    case createClient = "coaching.createClient"
    case join = "coaching.join"
    case newInviteCode = "coaching.newInviteCode"
    case removeClient = "coaching.removeClient"
    case records = "coaching.records"
    case push = "coaching.push"
    case sharedBodyEntries = "coaching.sharedBodyEntries"
    case sharedCheckIns = "coaching.sharedCheckIns"
    case bodyShares = "coaching.bodyShares"
    case checkInShares = "coaching.checkInShares"
    case setBodyShare = "coaching.setBodyShare"
    case setCheckInShare = "coaching.setCheckInShare"
}

/// The refusals a person can act on. An adapter answers with one of these in
/// place of the provider's text.
enum CoachingRefusal: String, Sendable {
    case expired, used, limit

    var reply: RecordValue { ["refusal": .string(rawValue)] }

    init?(_ reply: RecordValue) {
        guard let name = reply["refusal"].text else { return nil }
        self.init(rawValue: name)
    }

    func error(for operation: CoachingOperation) -> CoachingError {
        switch (self, operation) {
        case (.expired, .join): .expiredCode
        case (.used, .join): .usedCode
        case (.limit, .join): .tooManyCodes
        case (.limit, .createClient): .tooManyClients
        default: .unavailable
        }
    }
}

/// CoachingTransport over scoped requests. It reads PostgREST-shaped replies
/// and refuses malformed ones. AccountService checks the grant when a request
/// goes out and again when its reply comes back.
struct SessionCoachingTransport: CoachingTransport {
    /// The most rows one answer holds (web SPACE_PAGE).
    static let page = 1_000

    let send: @Sendable (ScopedRequest) async throws -> Data
    let choose: @Sendable (AccountType) async throws -> AccountType?

    private func call(_ operation: CoachingOperation, _ body: RecordValue = [:]) async throws -> RecordValue {
        let request = ScopedRequest(operation: operation.rawValue, body: try body.jsonData())
        let reply = try RecordValue(json: await send(request))
        if let refusal = CoachingRefusal(reply) { throw refusal.error(for: operation) }
        return reply
    }

    private func rows(_ operation: CoachingOperation, _ body: RecordValue = [:]) async throws -> [RecordValue] {
        guard let rows = try await call(operation, body).elements else { throw CoachingError.unavailable }
        return rows
    }

    // MARK: spaces

    static func space(_ row: RecordValue) throws -> CoachingSpace {
        guard let id = row["id"].text, !id.isEmpty, let name = row["name"].text,
              let role = row["role"].text.flatMap(CoachingRole.init(rawValue:)), let members = row["members"].int
        else { throw CoachingError.unavailable }
        var expires: Int64?
        if row["invite_expires_at"] != .null {
            guard let time = row["invite_expires_at"].text.flatMap(milliseconds) else { throw CoachingError.unavailable }
            expires = time
        }
        return CoachingSpace(id: id, name: name, inviteCode: row["invite_code"].text, inviteExpiresAt: expires, role: role,
                             personal: row["personal"] == true, trainerEmail: row["trainer_email"].text, members: members,
                             membership: try SupabaseSessionTransport.membership(row))
    }

    /// A timestamptz as PostgREST writes it, with any number of fraction digits.
    static func milliseconds(_ text: String) -> Int64? {
        var whole = text, fraction: Int64 = 0
        if let dot = text.firstIndex(of: ".") {
            let rest = text[text.index(after: dot)...]
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty else { return nil }
            let three = String((String(digits) + "00").prefix(3))
            fraction = Int64(three) ?? 0
            whole = String(text[..<dot]) + String(rest.dropFirst(digits.count))
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: whole) else { return nil }
        return Int64(date.timeIntervalSince1970) * 1_000 + fraction
    }

    private func one(_ operation: CoachingOperation, _ body: RecordValue) async throws -> CoachingSpace {
        guard let row = try await rows(operation, body).first else {
            // A wrong code comes back empty, because the server counts it.
            throw operation == .join ? CoachingError.invalidCode : CoachingError.denied
        }
        return try Self.space(row)
    }

    func mySpaces() async throws -> [CoachingSpace] { try await rows(.spaces).map { try Self.space($0) } }

    func setAccountType(_ type: AccountType) async throws -> AccountType? { try await choose(type) }

    func createClientSpace(name: String) async throws -> CoachingSpace {
        try await one(.createClient, ["name": .string(name)])
    }

    func joinSpace(code: String) async throws -> CoachingSpace {
        try await one(.join, ["code": .string(code)])
    }

    func newInviteCode(space: String) async throws -> CoachingSpace {
        try await one(.newInviteCode, ["space": .string(space)])
    }

    func removeClient(space: String) async throws -> CoachingSpace {
        try await one(.removeClient, ["space": .string(space)])
    }

    // MARK: sharing

    /// A set of IDs. Some servers wrap each in an object, or send one alone.
    static func ids(_ reply: RecordValue) -> Set<String> {
        let list = reply.elements ?? (reply == .null ? [] : [reply])
        return Set(list.compactMap { $0.text ?? $0.fields?.values.first?.text })
    }

    func shares() async throws -> CoachingShares {
        let body = try await call(.bodyShares)
        let checkIns = try await call(.checkInShares)
        return CoachingShares(body: Self.ids(body), checkIns: Self.ids(checkIns))
    }

    func setBodyShare(space: String, on: Bool) async throws {
        _ = try await call(.setBodyShare, ["space": .string(space), "on": .bool(on)])
    }

    func setCheckInShare(space: String, on: Bool) async throws {
        _ = try await call(.setCheckInShare, ["space": .string(space), "on": .bool(on)])
    }

    func sharedBodyEntries(space: String) async throws -> [CoachingRow] {
        try await rows(.sharedBodyEntries, ["space": .string(space)]).map { CoachingRow(kind: .bodyEntries, data: $0["data"]) }
    }

    func sharedCheckIns(since weekStart: String) async throws -> [SharedCheckIn] {
        try await rows(.sharedCheckIns, ["since": .string(weekStart)]).map { row in
            guard let space = row["space_id"].text else { throw CoachingError.unavailable }
            return SharedCheckIn(space: space, row: row["data"] == .null ? nil : row["data"])
        }
    }

    // MARK: records

    private struct RowID: Hashable {
        let kind: String
        let id: RecordKey
    }

    /// Every page in revision order. A row that changed between two pages
    /// comes again with a newer revision and replaces the first (web spaceRecords).
    func spaceRecords(space: String, kinds: [RecordKind], since: Int64?) async throws -> [CoachingRow] {
        var found = [RowID: CoachingRow](), order = [RowID]()
        var after: Int64 = 0
        while true {
            var body: RecordValue.Fields = ["space": .string(space), "kinds": .strings(kinds.map(\.rawValue)),
                                            "after": .integer(after)]
            if let since { body["since"] = .integer(since) }
            let page = try await rows(.records, .object(body))
            for row in page {
                guard let name = row["kind"].text, let id = row["id"].key else { throw CoachingError.unavailable }
                guard let kind = RecordKind(rawValue: name) else { continue }
                let key = RowID(kind: name, id: id)
                if found.updateValue(CoachingRow(kind: kind, data: row["data"]), forKey: key) == nil { order.append(key) }
            }
            guard page.count >= Self.page else { break }
            guard case .integer(let last)? = page.last?["rev"], last > after else { throw CoachingError.unavailable }
            after = last
        }
        return order.compactMap { found[$0] }
    }

    /// The reply names only rows the server refused or already had newer.
    func push(space: String, rows sent: [AssignmentRow]) async throws -> [PushVerdict] {
        let body = sent.map { item -> RecordValue in
            ["kind": .string(item.kind.rawValue), "id": item.row["id"], "data": item.row, "updated_at": item.row["updatedAt"]]
        }
        var refused = Set<RowID>()
        for row in try await rows(.push, ["space": .string(space), "rows": .array(body)]) where row["refused"].text != nil {
            guard let kind = row["kind"].text, let id = row["id"].key else { throw CoachingError.unavailable }
            refused.insert(RowID(kind: kind, id: id))
        }
        return sent.map { refused.contains(RowID(kind: $0.kind.rawValue, id: $0.row.id)) ? .refused($0.kind) : .accepted }
    }
}
