#if DEBUG
import Foundation
import WorkoutDomain
import WorkoutStore

extension SupabaseSessionTransport {
    // Only testingGoals() can supply a version. The ordinary HTTP adapter
    // still pins the owner's session and constructs every URL itself.
    func goalRecords(_ call: RecordValue, set: RecordSet, version: Int, space: ShownSpace,
                     access: String) async throws -> Data {
        guard version == ManualGoals.protocolVersion, goalRehearsalVersion == version else {
            throw SessionError.updateRequired
        }
        func rpc(_ name: String, _ body: RecordValue) async throws -> RecordValue {
            let request = try request("POST", url("rest/v1/rpc/" + name), body: body, bearer: access)
            let reply = try await fetch(request, .rest) { failure in
                switch failure["code"].text {
                case "P1100", "PGRST202", "42883": "update"
                case "P1112": "changed"
                default: nil
                }
            }
            if reply.data.isEmpty {
                if reply.value == "changed" { throw SessionError.goalChanged }
                throw SessionError.updateRequired
            }
            guard Self.plainRevisions(reply.data) else { throw SessionError.unavailable }
            return reply.value
        }

        if set == .account, call["rpc"] == "goal_protocol" {
            return try await rpc("goal_protocol", [:]).jsonData()
        }
        guard set == .space, space.id != ShownSpace.local.id, call["version"].int == version else {
            throw SessionError.updateRequired
        }
        var args: RecordValue.Fields = ["p_space": .string(space.id), "p_version": .integer(Int64(version))]
        if call["rpc"] == "goal_context", call["id"].key != nil {
            args["p_id"] = call["id"]
            let context = try await rpc("goal_context", .object(args))
            guard context != .null else { throw SessionError.goalChanged }
            return try RecordValue.array([context]).jsonData()
        }
        if call["rpc"] == "push_records", let rows = call["rows"].elements, (1...500).contains(rows.count) {
            args["p_rows"] = .array(rows)
            args["p_review"] = call.fields?["review"]
            let reply = try await rpc("push_records", .object(args))
            if let result = reply.elements, result.contains(where: { $0["review"] != .null }) {
                guard result.count == 1, !call.has("review"), result[0]["kind"] == "setPlans",
                      result[0]["refused"] == .null, result[0]["data"] == .null,
                      case .integer(let rev) = result[0]["review"]["rev"], rev > 0 else {
                    throw SessionError.unavailable
                }
                // The replicator verifies the exact sent row, slot, cursor
                // and local pending version before offering either choice.
                return try reply.jsonData()
            }
            return try Self.normalize(reply)
        }
        guard call["table"] == "records", case .integer(let after) = call["after"], after >= 0,
              case .integer(let limit) = call["limit"], (1...1_000).contains(limit),
              let kinds = call["kinds"].elements, !kinds.isEmpty,
              kinds.allSatisfy({ RecordKind(rawValue: $0.text ?? "")?.set == .space }) else {
            throw SessionError.unavailable
        }
        args["p_after"] = .integer(after)
        args["p_limit"] = .integer(limit)
        args["p_kinds"] = .array(kinds)
        let page = try await rpc("pull_goal_records", .object(args))
        return try Self.normalize(page)
    }
}
#endif
