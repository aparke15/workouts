#if DEBUG
import Foundation
import WorkoutDomain
import WorkoutStore

// The offline UI fixture uses the same clock/merge rules as SQLite.
// The paired browser/Swift test exercises the real PostgreSQL decisions.
extension SyntheticAccountServer {
    public func peerGoal(space: String, id: String, weight: Int64, at: Int64) throws {
        try mutate("peer goal") { state in
            guard let i = state.rows.firstIndex(where: { $0.space == space && $0.kind == "setPlans" && $0.id == id }),
                  var fields = try RecordValue(json: Data(state.rows[i].data.utf8)).fields else {
                throw SessionError.unavailable
            }
            fields["override"] = ["weight": .integer(weight), "propagate": false]
            fields["overrideAt"] = .integer(at)
            fields["updatedAt"] = .integer(at)
            state.revision += 1
            state.rows[i].rev = state.revision
            state.rows[i].data = String(decoding: try RecordValue.object(fields).jsonData(), as: UTF8.self)
        }
    }

    static func goalContext(_ space: String, _ account: String, _ id: String, _ state: State) throws -> RecordValue {
        func load(_ kind: String, _ id: String?) throws -> (row: RecordValue, rev: RecordValue) {
            guard let found = state.rows.first(where: { $0.space == space && $0.kind == kind && $0.id == id }) else {
                return (.null, .null)
            }
            return (try RecordValue(json: Data(found.data.utf8)), .integer(found.rev))
        }
        let plan = try load("setPlans", id)
        let ex = try load("exercises", plan.row["exerciseId"].text)
        let program = try load("programs", plan.row["programId"].text)
        let day = try load("days", ex.row["dayId"].text)
        let client = state.memberships[account]?.contains { $0.id == space && $0.role == "client" } == true
        let binding: RecordValue = [
            "role": client ? "client" : "trainer", "exercise": ex.rev, "day": day.rev, "program": program.rev
        ]
        return ["plan": plan.row, "rev": plan.rev, "exercise": ex.row, "day": day.row,
                "program": program.row, "binding": binding]
    }

    static func goalPush(_ rows: [RecordValue], _ request: RecordValue, _ space: String, _ account: String,
                         _ now: Int64, _ state: inout State) throws -> [RecordValue] {
        let rules = try ManualGoals.rehearsal(web: 2, iphone: 2, server: 2)
        var decisions = request["review"].elements ?? []
        var next = state
        var responses = [RecordValue]()
        for row in rows {
            guard row["kind"] == "setPlans", let id = row["id"].text else { throw SessionError.unavailable }
            let context = try goalContext(space, account, id, state)
            let local = row["data"], remote = context["plan"]
            let keep = (local["updatedAt"].number ?? 0) >= (remote["updatedAt"].number ?? 0)
            let merged: RecordValue
            if remote == .null {
                merged = local
            } else {
                switch try rules.combine(local: local, remote: remote, keepLocalRow: keep) {
                case .merged(let winner):
                    merged = winner
                case .review:
                    let pair: RecordValue = ["local": local, "remote": remote, "rev": context["rev"]]
                    if !request.has("review") {
                        return [["kind": "setPlans", "id": row["id"], "review": pair]]
                    }
                    guard context["binding"]["role"] == "trainer" else { throw SessionError.denied }
                    guard let i = decisions.firstIndex(where: { $0["local"] == local }) else {
                        throw SessionError.goalChanged
                    }
                    let choice = decisions.remove(at: i)
                    guard choice["rev"] == context["rev"], choice["remote"] == remote,
                          !choice.has("binding") || choice["binding"] == context["binding"],
                          choice["side"] == "local" || choice["side"] == "remote" else { throw SessionError.goalChanged }
                    let stamp = try max(now, (rules.clock(local) ?? -1) + 1, (rules.clock(remote) ?? -1) + 1)
                    let selected = choice["side"] == "local" ? local : remote
                    guard var fields = try rules.withChoice(keep ? local : remote, from: selected).fields else {
                        throw SessionError.unavailable
                    }
                    fields["overrideAt"] = .integer(stamp)
                    merged = .object(fields)
                }
            }
            let wire: RecordValue = ["kind": "setPlans", "id": row["id"], "data": merged, "updated_at": merged["updatedAt"]]
            if merged != remote { _ = store([wire], .space, owner: "", space: space, &next) { _ in nil } }
            if merged != local {
                let saved = try goalContext(space, account, id, next)
                responses.append(["kind": "setPlans", "id": row["id"], "data": saved["plan"],
                                  "updated_at": saved["plan"]["updatedAt"], "rev": saved["rev"]])
            }
        }
        guard decisions.isEmpty else { throw SessionError.goalChanged }
        state = next
        return responses
    }
}
#endif
