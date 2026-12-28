#if os(macOS) && DEBUG && WORKOUT_GOAL_REHEARSAL
import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

private struct GoalIDs: IDSource {
    func nextID() -> String { UUID().uuidString }
}

/// Only the paired Vitest runs this case. A new SQLite database receives
/// the unsent contents of a web backup for each synthetic account.
private final class GoalPeer: NSObject, SyncTransport, URLSessionTaskDelegate {
    let base: URL
    let session = URLSession(configuration: .ephemeral)

    override init() {
        let port = UInt16(ProcessInfo.processInfo.environment["WORKOUT_GOAL_LOOPBACK_PORT"] ?? "") ?? 0
        precondition(port > 0)
        base = URL(string: "http://127.0.0.1:\(port)")!
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func exchange(_ path: String, _ bytes: Data) async throws -> Data {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = "POST"
        request.httpBody = bytes
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request, delegate: self)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    func send(_ request: Data, in destination: ShownSpace, set: RecordSet) async throws -> Data {
        guard set == .space, case .account = destination.owner else { throw ReplicationError.invalidScope }
        return try await exchange("records", request)
    }
}

final class MixedGoalTests: XCTestCase {
    func testBrowserAndSwiftReconcilePersonalGoals() async throws {
        XCTAssertFalse(LiveSync.isEnabled)
        let peer = GoalPeer()
        defer { peer.session.invalidateAndCancel() }
        let rules = try ManualGoals.rehearsal(web: 2, iphone: 2, server: 2)
        var seen = Set<String>()
        while true {
            let data = try await peer.exchange("next", Data("{}".utf8))
            let input = try RecordValue(json: data)
            let mode = try XCTUnwrap(input["mode"].text)
            if mode == "done" { break }
            guard seen.insert(mode).inserted else { throw StoreError.invalidRecord }
            let space = try ShownSpace(owner: .account(XCTUnwrap(input["owner"].text)), id: XCTUnwrap(input["space"].text))
            let write = try TrainingWrite(at: Int64(XCTUnwrap(input["at"].int)), ids: GoalIDs()).rehearsing(rules)
            let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            addTeardownBlock { try FileManager.default.removeItem(at: directory) }
            let url = directory.appending(path: "goals.sqlite")
            let ordinary = mode == "push" || mode == "pull"
            let initial = try WorkoutStore(url: url, initialSpace: space)
            try await initial.command(in: space) { tx in
                for kind in RecordSet.space.kinds {
                    let rows = try XCTUnwrap(input["records"][kind.rawValue].elements)
                    for row in rows { try tx.write(kind, row) }
                }
                let restored = try XCTUnwrap(input["restored"].elements)
                XCTAssertEqual(!restored.isEmpty, mode.hasPrefix("trained-dated-"))
                for plan in restored { try tx.saveBaseline(plan) }
                if ordinary { try tx.setCursor(.space, revision: 0, knownKinds: RecordSet.space.kinds) }
            }

            // Reopen SQLite between preview and confirmation. Recreate the
            // comparison from durable state and refuse a previous connection.
            let first = Replicator(store: initial, transport: peer, manualGoals: rules)
            if ordinary {
                let held = try await ordinaryReview(first, in: space, pull: mode == "pull")
                XCTAssertEqual(held.local["override"]["weight"], 60)
                XCTAssertEqual(held.remote["override"]["weight"], 80)
                let reopened = try WorkoutStore(url: url)
                let next = Replicator(store: reopened, transport: peer, manualGoals: rules)
                do {
                    try await next.confirmManual([.init(review: held, side: .local)], in: space)
                    XCTFail("accepted a stale connection")
                } catch ManualGoals.Failure.changed {}
                let fresh = try await ordinaryReview(next, in: space, pull: mode == "pull")
                XCTAssertEqual(fresh.local, held.local)
                XCTAssertEqual(fresh.remote, held.remote)
                try await next.confirmManual([.init(review: fresh, side: mode == "push" ? .local : .incoming)], in: space)
                try await next.syncSpace(in: space, stamp: { write })
            } else if mode == "set" || mode == "clear" {
                try await first.syncSpace(in: space, stamp: { write })
            } else {
                let held = try await stagedReview(first, in: space, write: write)
                let reopened = try WorkoutStore(url: url)
                let next = Replicator(store: reopened, transport: peer, manualGoals: rules)
                let review = try await stagedReview(next, in: space, write: write)
                XCTAssertEqual(review.groups, held.groups)
                XCTAssertEqual(review.copyNames, held.copyNames)
                let resolution: GoalResolution
                if mode == "copy" {
                    XCTAssertNotNil(review.blocked)
                    XCTAssertEqual(review.copyNames.count, 1)
                    resolution = try XCTUnwrap(review.keepBothCopies())
                } else {
                    XCTAssertNil(review.blocked)
                    XCTAssertNil(review.keepBothCopies())
                    XCTAssertEqual(review.groups.map(\.week).sorted(), mode == "multiple" ? [3, 4] : [4])
                    var sides = [Int: GoalSide]()
                    for (i, group) in review.groups.enumerated() {
                        XCTAssertEqual(group.manualOnly, !mode.hasPrefix("trained-"))
                        sides[i] = group.week == 3 || mode.hasSuffix("-local") ? .local : .incoming
                    }
                    resolution = try XCTUnwrap(review.resolution(sides))
                }
                try await next.syncSpace(in: space, resolution: resolution, stamp: { write })
            }
            let final = try WorkoutStore(url: url)
            let settled = Replicator(store: final, transport: peer, manualGoals: rules)
            try await settled.syncSpace(in: space, stamp: { write })
            let snapshot = try await final.command(in: space) { tx -> RecordValue in
                var rows: RecordValue.Fields = [:]
                for kind in RecordSet.space.kinds {
                    XCTAssertTrue(try tx.pendingKeys(kind).isEmpty)
                    rows[kind.rawValue] = .array(try tx.historyRows(kind))
                }
                return .object(rows)
            }
            let result = try await peer.exchange("verify", snapshot.jsonData())
            XCTAssertEqual(try RecordValue(json: result)["ok"], true)
        }
        XCTAssertEqual(seen, ["set", "clear", "multiple", "trained-local", "trained-remote",
                              "trained-dated-local", "trained-dated-remote", "copy", "push", "pull"])
    }

    private func ordinaryReview(_ replicator: Replicator, in space: ShownSpace, pull: Bool) async throws -> ManualGoalReview {
        do { _ = try await replicator.replicate(.space, in: space, pullOnly: pull) }
        catch let review as ManualGoalReview { return review }
        throw ManualGoals.Failure.changed
    }

    private func stagedReview(_ replicator: Replicator, in space: ShownSpace, write: TrainingWrite) async throws -> GoalConflict {
        do { try await replicator.syncSpace(in: space, stamp: { write }) }
        catch let review as GoalConflict { return review }
        throw GoalReviewError.changed
    }
}
#endif
