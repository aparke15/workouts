import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

/// The iPhone's half of ios/scripts/signed-in-files.test.ts: web's signed-in
/// backup, restored into every space it names, then backed up again. Does
/// nothing without SIGNED_IN_REPLAY_DIR. See ios/docs/phone-backups.md. Synthetic data only.
final class SignedInRoundTripTests: XCTestCase {
    private struct IDs: IDSource {
        let counter = OSAllocatedUnfairLock(initialState: 0)
        func nextID() -> String { counter.withLock { $0 += 1; return "ios-\($0)" } }
    }

    func testRestoresWebsFileAndBacksUpAgain() async throws {
        guard let path = ProcessInfo.processInfo.environment["SIGNED_IN_REPLAY_DIR"] else { return }
        let folder = URL(fileURLWithPath: path)
        func file(_ name: String) -> URL { folder.appending(path: name + ".json") }
        let pass = FileManager.default.fileExists(atPath: file("web-2").path) ? 2 : 1
        let data = try Data(contentsOf: file("web-\(pass)"))
        let web = try RecordValue(json: data)
        XCTAssertEqual(web["source"], "server")
        let sections = try XCTUnwrap(web["spaces"].elements)
        XCTAssertGreaterThan(sections.count, 1)

        let clock = OSAllocatedUnfairLock(initialState: Int64(Date.now.timeIntervalSince1970 * 1000))
        let ids = IDs()
        @Sendable func stamp() -> TrainingWrite { TrainingWrite(at: clock.withLock { $0 += 10; return $0 }, ids: ids) }

        // The same account on this server: empty the first time, then as the iPhone left it.
        let remote = SyntheticAccountServer(now: { clock.withLock { $0 } })
        let before = pass == 1 ? nil : try RecordValue(json: Data(contentsOf: file("phone-1")))
        try remote.mutate { state in
            state.seeded.append("synthetic-a")
            state.accountTypes["synthetic-a"] = "trainer"
            state.memberships["synthetic-a"] = sections.map {
                .init(id: $0["id"].text ?? "", role: $0["personal"] == true ? "personal" : "trainer")
            }
            func add(_ rows: RecordValue, _ set: RecordSet, space: String?) throws {
                for kind in set.kinds {
                    for row in rows[kind.rawValue].elements ?? [] {
                        state.revision += 1
                        state.rows.append(.init(set: set == .space ? "space" : "account", owner: set == .space ? "" : "synthetic-a",
                                                space: space, kind: kind.rawValue, id: row.id.string ?? "", rev: state.revision,
                                                data: String(decoding: try row.jsonData(), as: UTF8.self)))
                    }
                }
            }
            for section in before?["spaces"].elements ?? [] { try add(section["records"], .space, space: section["id"].text) }
            if let before { try add(before["account"], .account, space: nil) }
            if pass == 1 {
                // Deleted on another device after web made its file.
                let gone = clock.withLock { $0 }
                try add(["setLogs": .array([["id": "log-late", "programId": "p", "exerciseId": "e", "setPlanId": "s", "week": 1,
                                             "date": .integer(gone), "done": true, "createdAt": 1,
                                             "updatedAt": .integer(gone), "deletedAt": .integer(gone)]])],
                        .space, space: sections[0]["id"].text)
            }
        }

        let own = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: own) }
        let store = try WorkoutStore(url: own.appending(path: "w.sqlite"))
        let account = AccountService(store: store, environment: .synthetic(remote, folder: own), stamp: stamp)
        _ = await account.start(online: true)
        let sent = try await account.sendCode(to: "a@example.invalid", captcha: nil)
        _ = try await account.verify(try XCTUnwrap(sent.attempt).id, code: SyntheticAccountServer.code, captcha: nil)

        let backup = try BackupFile(data, now: clock.withLock { $0 })
        var merged = 0
        for (index, section) in sections.enumerated() {
            let id = try XCTUnwrap(section["id"].text)
            var ready = await account.sync(online: true)
            var scope = try XCTUnwrap(ready.trainingScope)
            if scope.shown.id != id {
                ready = try await account.request(.switchSpace(id), from: scope, online: true)
                scope = try XCTUnwrap(ready.trainingScope)
                _ = await account.sync(online: true)
            }
            let info = try XCTUnwrap(ready.context?.shownSpace).backupInfo
            for again in [false, true] {
                let preview = try await account.perform(in: scope) {
                    try $0.previewRestore(backup, includeAccount: true, shown: info)
                }
                XCTAssertEqual(preview.section, index, "the file's section for the shown space")
                let write = stamp()
                let count = try await account.perform(in: scope) {
                    try $0.confirmRestore(preview, write, resolution: nil, signedIn: true).merged
                }
                if again { XCTAssertEqual(count, 0, "a second restore adds nothing") } else { merged += count }
                let settled = await account.sync(online: true)
                XCTAssertEqual(settled.pending, 0)
                XCTAssertEqual(settled.refused, 0)
            }
            if pass == 2, index == 0 {
                // The iPhone deletes a set that web still has.
                let write = stamp()
                try await account.perform(in: scope) { tx in
                    let row = try XCTUnwrap(tx.record(.setLogs, id: "log-kept"))
                    var fields = try XCTUnwrap(RecordValue(json: Data(row.payload.utf8)).fields)
                    fields["updatedAt"] = .integer(write.at)
                    fields["deletedAt"] = .integer(write.at)
                    try tx.write(.setLogs, .object(fields))
                }
                _ = await account.sync(online: true)
            }
        }
        // Pass 1 fills an empty account. Pass 2 brings only what web changed since.
        if pass == 2 { XCTAssertEqual(merged, 2) } else { XCTAssertGreaterThan(merged, 100) }

        let last = await account.snapshot()
        let made = try await account.backup(in: try XCTUnwrap(last.trainingScope), online: true, at: clock.withLock { $0 })
        XCTAssertEqual(made.source, .server)
        try made.data.write(to: file("phone-\(pass)"), options: .withoutOverwriting)
    }
}
