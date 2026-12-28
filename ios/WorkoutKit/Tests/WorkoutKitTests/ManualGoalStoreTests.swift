#if DEBUG
import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

private func manualPlan(_ weight: Int64, at: Int64?, updated: Int64) -> RecordValue {
    var fields = manual.fields!
    fields["override"] = ["weight": .integer(weight), "reps": 5, "propagate": false]
    fields["overrideAt"] = at.map(RecordValue.integer)
    fields["updatedAt"] = .integer(updated)
    return .object(fields)
}

extension WorkoutStoreTests {
    func testManualGoalCommandsStampExplicitSetClearAndPropagationOnlyWhenEnabled() async throws {
        let rules = try ManualGoals.rehearsal(web: 2, iphone: 2, server: 2)
        for optIn in [false, true] {
            let store = try WorkoutStore(url: temporaryStoreURL())
            try await store.command(in: .local) { tx in
                func at(_ time: Int64) -> TrainingWrite {
                    let write = stamp("new", time)
                    return optIn ? write.rehearsing(rules) : write
                }
                var program = block("p").fields!
                program["weeks"] = 3
                try tx.write(.programs, .object(program))
                try tx.write(.days, day("d", "p"))
                try tx.write(.exercises, exercise)
                try tx.write(.setPlans, manual)
                try tx.regenerate("p", at(60))
                func plan(_ tx: borrowing StoreCommand, _ id: RecordKey) throws -> RecordValue {
                    try XCTUnwrap(tx.historyRows(.setPlans).first { $0.id == id })
                }
                XCTAssertNil(try rules.clock(plan(tx, "e:w1:s1")), "regeneration must not date an old override")
                XCTAssertEqual(try rules.clock(plan(tx, "e:w3:s1")), optIn ? 0 : nil)
                try tx.setGoal(program: "p", plan: "e:w3:s1", weight: 75, reps: 6, future: false, at(100))
                XCTAssertEqual(try rules.clock(plan(tx, "e:w3:s1")), optIn ? 100 : nil)
                try tx.setGoal(program: "p", plan: "e:w2:s1", weight: 65, reps: 5, future: true, at(80))
                XCTAssertEqual(try rules.clock(plan(tx, "e:w2:s1")), optIn ? 80 : nil)
                XCTAssertEqual(try rules.clock(plan(tx, "e:w3:s1")), optIn ? 101 : nil)
                XCTAssertFalse(try plan(tx, "e:w3:s1").has("override"))
                try tx.clearGoal(program: "p", plan: "e:w2:s1", metric: .weighted, at(120))
                try tx.regenerate("p", at(999))
                XCTAssertEqual(try rules.clock(plan(tx, "e:w2:s1")), optIn ? 120 : nil)
                XCTAssertEqual(try rules.clock(plan(tx, "e:w3:s1")), optIn ? 101 : nil)
                XCTAssertNil(try rules.clock(plan(tx, "e:w1:s1")))
                XCTAssertEqual(try rules.clock(plan(tx, "e:w1:s2")), optIn ? 0 : nil)
            }
        }
    }

    func testManualGoalPullRollsBackWholePageAndRejectsStaleLocalDecision() async throws {
        let rules = try ManualGoals.rehearsal(web: 2, iphone: 2, server: 2)
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: home)
        let local = manualPlan(60, at: nil, updated: 500)
        let incoming = manualPlan(80, at: 200, updated: 200)
        try await store.command(in: home) { tx in
            try tx.write(.setPlans, local)
            try tx.setCursor(.space, revision: 3, knownKinds: RecordSet.space.kinds)
        }
        let server = LoadTransport([.pull(3, [arrival(4, .programs, block("new")), arrival(5, .setPlans, incoming)])])
        let client = Replicator(store: store, transport: server, manualGoals: rules)
        do {
            _ = try await client.replicate(.space, in: home, pullOnly: true)
            XCTFail("unresolved pull advanced")
        } catch let review as ManualGoalReview {
            XCTAssertEqual(review.local, local)
            XCTAssertEqual(review.remote, incoming)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try tx.cursor(.space)?.revision, 3)
                XCTAssertNil(try tx.record(.programs, id: "new"))
                XCTAssertEqual(try tx.historyRows(.setPlans), [local])
                XCTAssertEqual(try tx.pendingKeys(.setPlans), [local.id])
                try tx.write(.setPlans, manualPlan(90, at: 501, updated: 501))
            }
            do {
                try await client.confirmManual([.init(review: review, side: .incoming)], in: home)
                XCTFail("sent a stale choice")
            } catch ManualGoals.Failure.changed {}
        }
        let count = await server.index
        XCTAssertEqual(count, 1)
    }

    func testManualGoalIgnoresLateAnswerAndRejectsIncompleteBatch() async throws {
        let rules = try ManualGoals.rehearsal(web: 2, iphone: 2, server: 2)
        for late in [true, false] {
            let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: home)
            let local = manualPlan(60, at: nil, updated: 500)
            let incoming = manualPlan(80, at: 200, updated: 200)
            let edited = manualPlan(97, at: 700, updated: 700)
            let review = try await store.command(in: home) { tx in
                try tx.write(.setPlans, local)
                return try tx.manualReview(rules, remote: incoming, revision: 12)
            }
            let accepted = arrival(13, .setPlans, manualPlan(80, at: 600, updated: 500))
            let server = LoadTransport([.push(.setPlans, ["e:w1:s1"], reply: late ? [accepted] : [])]) { _, body in
                XCTAssertEqual(body["version"], 2)
                XCTAssertEqual(body["review"], .array([review.request(.incoming)]))
                if late { try await store.command(in: home) { try $0.write(.setPlans, edited) } }
            }
            let client = Replicator(store: store, transport: server, manualGoals: rules)
            do {
                try await client.confirmManual([.init(review: review, side: .incoming)], in: home)
                XCTFail("a late or incomplete acknowledgement settled the row")
            } catch ManualGoals.Failure.changed { XCTAssertTrue(late) }
            catch ReplicationError.invalidResponse { XCTAssertFalse(late) }
            try await store.command(in: home) { tx in
                XCTAssertEqual(try tx.historyRows(.setPlans), [late ? edited : local])
                XCTAssertEqual(try tx.pendingKeys(.setPlans), [local.id])
            }
        }
    }
}
#endif
