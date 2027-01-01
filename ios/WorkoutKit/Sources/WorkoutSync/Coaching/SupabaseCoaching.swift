import Foundation
import WorkoutDomain
import WorkoutStore

/// The coaching calls on the live adapter. Each is one the web client makes
/// (src/sync/supabase.ts). It stays behind LiveSync.isEnabled like the rest,
/// and SupabaseContractTests replays it against replies recorded from
/// supabase/schema.sql.
///
/// Unlike sync, these name a space other than the shown one. The server
/// decides whether this account may use it.
extension SupabaseSessionTransport {
    package func scoped(_ request: ScopedRequest, for binding: SyncBinding, access: String) async throws -> Data {
        guard case .account = binding.space.owner else { throw SessionError.unauthorized }
        let body = try RecordValue(json: request.body)
        if let library = LibraryOperation(rawValue: request.operation) {
            return try await self.library(library, body, access: access)
        }
        guard let operation = CoachingOperation(rawValue: request.operation) else { throw SessionError.unavailable }
        switch operation {
        case .records:
            return try await clientRecords(body, access: access)
        case .push:
            guard let rows = body["rows"].elements, (1...500).contains(rows.count),
                  rows.allSatisfy({ $0["kind"].text.flatMap(RecordKind.init(rawValue:))?.set == .space })
            else { throw SessionError.unavailable }
            let arguments: RecordValue = ["p_space": try Self.space(body), "p_rows": .array(rows)]
            return try await revised(rpc("push_records", arguments, access))
        default:
            let (name, arguments) = try Self.call(operation, body)
            let call = try rpc(name, arguments, access)
            let reply = try await fetch(call, .rest, refusal: { Self.refusal(operation, $0)?.reply })
            return try reply.value.jsonData()
        }
    }

    private func rpc(_ name: String, _ arguments: RecordValue, _ access: String) throws -> URLRequest {
        try request("POST", url("rest/v1/rpc/" + name), body: arguments, bearer: access)
    }

    private static func space(_ body: RecordValue) throws -> RecordValue {
        guard let id = body["space"].text, !id.isEmpty, id != ShownSpace.local.id else { throw SessionError.unavailable }
        return .string(id)
    }

    private static func text(_ body: RecordValue, _ field: String) throws -> RecordValue {
        guard let value = body[field].text, !value.isEmpty else { throw SessionError.unavailable }
        return .string(value)
    }

    private static func share(_ name: String, _ body: RecordValue) throws -> (String, RecordValue) {
        guard case .bool(let on) = body["on"] else { throw SessionError.unavailable }
        return (name, ["p_space": try space(body), "p_on": .bool(on)])
    }

    private static func call(_ operation: CoachingOperation, _ body: RecordValue) throws -> (String, RecordValue) {
        switch operation {
        case .spaces: return ("my_spaces", [:])
        case .createClient: return ("create_space", ["p_name": try text(body, "name"), "p_personal": false])
        case .join: return ("join_space", ["p_code": try text(body, "code")])
        case .newInviteCode: return ("new_invite_code", ["p_space": try space(body)])
        case .removeClient: return ("remove_client", ["p_space": try space(body)])
        case .sharedBodyEntries: return ("shared_body_entries", ["p_space": try space(body)])
        case .sharedCheckIns: return ("shared_check_ins", ["p_since": try text(body, "since")])
        case .bodyShares: return ("my_body_shares", [:])
        case .checkInShares: return ("my_check_in_shares", [:])
        case .setBodyShare: return try share("set_body_share", body)
        case .setCheckInShare: return try share("set_check_in_share", body)
        case .records, .push: throw SessionError.unavailable
        }
    }

    /// join_space gives an expired and a used code the same SQLSTATE, so only
    /// its message tells them apart. The message picks a case and goes no
    /// further. Reworded, it falls back to a plain refusal.
    static func refusal(_ operation: CoachingOperation, _ body: RecordValue) -> CoachingRefusal? {
        guard operation == .join || operation == .createClient else { return nil }
        let code = body["code"].text
        if code == "54000" { return .limit }
        guard operation == .join, code == "42501", let message = body["message"].text else { return nil }
        if message.contains("has expired") { return .expired }
        return message.contains("already been used") ? .used : nil
    }

    private func revised(_ request: URLRequest) async throws -> Data {
        let reply = try await fetch(request, .rest)
        guard Self.plainRevisions(reply.data) else { throw SessionError.unavailable }
        return try Self.normalize(reply.value)
    }

    private func clientRecords(_ body: RecordValue, access: String) async throws -> Data {
        guard let space = try Self.space(body).text, case .integer(let after) = body["after"], after >= 0,
              let kinds = body["kinds"].elements?.compactMap(\.text), !kinds.isEmpty,
              kinds.allSatisfy({ RecordKind(rawValue: $0)?.set == .space })
        else { throw SessionError.unavailable }
        var query = [("select", "kind,id,data,updated_at,rev"), ("space_id", "eq." + space),
                     ("kind", "in.(" + kinds.joined(separator: ",") + ")"), ("rev", "gt.\(after)")]
        if body.has("since") {
            guard case .integer(let since) = body["since"] else { throw SessionError.unavailable }
            query.append(("updated_at", "gt.\(since)"))
        }
        query += [("order", "rev.asc"), ("limit", "\(SessionCoachingTransport.page)")]
        return try await revised(request("GET", url("rest/v1/records", query), bearer: access))
    }
}
