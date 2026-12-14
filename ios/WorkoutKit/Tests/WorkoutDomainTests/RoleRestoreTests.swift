import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

extension PhoneBackupTests {
    private var coach: ShownSpace { ShownSpace(owner: .account("alex"), id: "space-coach") }
    private var stamp: TrainingWrite { TrainingWrite(at: 1_800_000_000_000, ids: Counter(offset: 0)) }
    private var client: RestoreMembership { .client(spaceID: coach.id) }

    private func file(_ records: JSON, id: JSON = "space-coach", role: JSON = "client",
                      personal: Bool = false, account: JSON = [:]) throws -> Data {
        let section: JSON = ["id": id, "name": "test", "role": role, "personal": .bool(personal), "records": records]
        let raw: JSON = ["format": "liftlog-backup", "version": 1, "source": "phone",
                         "spaces": .array([section]), "account": account]
        return try raw.jsonData()
    }

    private func expect<E: Error & Equatable>(_ expected: E, line: UInt = #line,
                                             _ action: () async throws -> Void) async {
        do {
            try await action()
            XCTFail("Expected \(expected)", line: line)
        } catch {
            XCTAssertEqual(error as? E, expected, "Got \(error)", line: line)
        }
    }

    func testRoleTargetMatrixMatchesAllSyncedV2Decisions() async throws {
        let actions = try Fixture.load("backup-merge-restore").actions
        for step in actions[9...23] {
            let args = step["args"], source = args["section"], shown = args["ctx"]["shown"]
            let space = ShownSpace(owner: .account("alex"), id: shown["id"].text ?? ShownSpace.local.id)
            let store = try WorkoutStore(url: temporaryURL(), initialSpace: space)
            let membership: RestoreMembership
            if shown == .null { membership = .awaitingFirstSpace }
            else if shown["role"] == "client" { membership = .client(spaceID: space.id) }
            else { membership = .trainer(spaceID: space.id, personal: shown["personal"] == true) }
            try await store.installRestoreSession(accountID: "alex", membership: membership, in: space)
            var section = try XCTUnwrap(source.fields)
            section["records"] = ["programs": .array([["id": "p", "updatedAt": 1, "deletedAt": 1]])]
            let raw: JSON = ["format": "liftlog-backup", "version": 1, "source": "server",
                             "spaces": .array([.object(section)]), "account": [:]]
            let choice = RestoreSelection.section(0, includeAccount: false)
            let bytes = try raw.jsonData()
            let expected = step["result"]
            if expected["ok"] == true {
                let preview = try await store.previewRoleRestore(bytes, in: space, selection: choice, now: stamp.at)
                XCTAssertEqual(preview.section, source)
                XCTAssertEqual(preview.asClient, expected["asClient"] == true)
                let n = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: choice, stamp)
                XCTAssertEqual(n, preview.asClient ? 0 : 1)
            } else {
                await expect(RoleRestoreError.denied(try XCTUnwrap(expected["why"].text))) {
                    _ = try await store.previewRoleRestore(bytes, in: space, selection: choice, now: stamp.at)
                }
                try await store.command(in: space) { tx in
                    XCTAssertEqual(tx.version, 1)
                    XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 0)
                }
            }
        }
    }

    func testRoleServerSelectsOnlyMatchingClientSectionAndOptionalAccount() async throws {
        let server = try Fixture.load("backup-server-v1").actions[5]["result"]
        let data = try server.jsonData()
        let space = coach
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url, initialSpace: space)
        try await store.installRestoreSession(accountID: "alex", membership: client, in: space)
        for index in [-1, 2] {
            await expect(RoleRestoreError.invalidSection) {
                _ = try await store.previewRoleRestore(data, in: space, selection: .section(index, includeAccount: true), now: stamp.at)
            }
        }
        await expect(RoleRestoreError.denied("you’re the client here: switch to your own programs to restore it")) {
            _ = try await store.previewRoleRestore(data, in: space, selection: .section(0, includeAccount: true), now: stamp.at)
        }
        for (account, changes) in [(false, 2), (true, 2), (true, 0)] {
            let choice = RestoreSelection.section(1, includeAccount: account)
            let preview = try await store.previewRoleRestore(data, in: space, selection: choice, now: stamp.at)
            XCTAssertEqual(preview.source, "server")
            XCTAssertEqual(preview.exportedAt, server["exportedAt"])
            XCTAssertEqual(preview.summary.count, 3)
            XCTAssertEqual(preview.section?["id"], "space-coach")
            XCTAssertEqual(preview.availableAccountRows, 2)
            XCTAssertTrue(preview.asClient)
            XCTAssertEqual(preview.spaceCounts["trainers"], 2)
            XCTAssertEqual(preview.spaceCounts["same"], account ? 2 : 0)
            XCTAssertEqual(preview.accountCounts["added"].int, account ? changes : 0)
            XCTAssertEqual(preview.changes, changes)
            let n = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: choice, stamp)
            XCTAssertEqual(n, changes)
            try await store.command(in: space) { tx in
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE record_set = 'space'"), 2)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE record_set = 'account'"), account ? 2 : 0)
                XCTAssertEqual(try tx.record(.setLogs, id: "c-log")?.pending, 1)
                XCTAssertEqual(try tx.record(.programStates, id: "c-plan")?.pending, 1)
                XCTAssertNil(try tx.record(.programs, id: "c-plan"))
                XCTAssertNil(try tx.record(.days, id: "c-day"))
                XCTAssertEqual(tx.version, account ? 3 : 2)
            }
        }
        let reopened = try WorkoutStore(url: url)
        let choice = RestoreSelection.section(1, includeAccount: true)
        await expect(RoleRestoreError.noSession) {
            _ = try await reopened.previewRoleRestore(data, in: space, selection: choice, now: stamp.at)
        }
        try await reopened.installRestoreSession(accountID: "alex", membership: client, in: space)
        let repeated = try await reopened.previewRoleRestore(data, in: space, selection: choice, now: stamp.at)
        XCTAssertEqual(repeated.changes, 0)
        XCTAssertEqual(repeated.accountCounts["same"], 2)
    }

    func testRoleClientOneOffsAndExcludedStructureMatchV2Plan() async throws {
        let action = try Fixture.load("backup-merge-restore").actions[35]
        let bytes = try file(action["args"]["section"]["records"])
        let store = try WorkoutStore(url: temporaryURL(), initialSpace: coach)
        try await store.installRestoreSession(accountID: "alex", membership: client, in: coach)
        let choice = RestoreSelection.section(0, includeAccount: false)
        let preview = try await store.previewRoleRestore(bytes, in: coach, selection: choice, now: stamp.at)
        let expected = action["result"]
        XCTAssertEqual(preview.spaceCounts, expected["space"])
        XCTAssertEqual(preview.accountCounts, expected["account"])
        XCTAssertEqual(preview.changes, 3)
        let n = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: choice, stamp)
        XCTAssertEqual(n, 3)
        try await store.command(in: coach) { tx in
            for put in try XCTUnwrap(expected["put"].elements) {
                let kind = try XCTUnwrap(RecordKind(rawValue: put.requiredString("kind")))
                let row = try XCTUnwrap(tx.record(kind, key: put["row"].id))
                XCTAssertEqual(try JSON(json: Data(row.payload.utf8)), put["row"])
                XCTAssertEqual(row.pending, 1)
            }
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 3)
        }
    }

    func testRoleTrainerSameSpacePersonalTransferAndAccountOnly() async throws {
        let raw = try Fixture.load("backup-server-v1").actions[5]["result"]
        let data = try raw.jsonData()
        let space = ShownSpace(owner: .account("alex"), id: "new-personal")
        let store = try WorkoutStore(url: temporaryURL(), initialSpace: space)
        try await store.installRestoreSession(accountID: "alex", membership: .trainer(spaceID: space.id, personal: true), in: space)
        let account = try await store.previewRoleRestore(data, in: space, selection: .accountOnly, now: stamp.at)
        XCTAssertNil(account.section)
        XCTAssertEqual(account.spaceCounts["added"], 0)
        let count = try await store.confirmRoleRestore(account, confirmedOwner: "alex", selection: .accountOnly, stamp)
        XCTAssertEqual(count, 2)
        let choice = RestoreSelection.section(0, includeAccount: false)
        let own = try await store.previewRoleRestore(data, in: space, selection: choice, now: stamp.at)
        XCTAssertEqual(own.section?["id"], "space-mine")
        XCTAssertEqual(own.changes, 49)
        XCTAssertFalse(own.asClient)
        let n = try await store.confirmRoleRestore(own, confirmedOwner: "alex", selection: choice, stamp)
        XCTAssertEqual(n, 49)
        let again = try await store.previewRoleRestore(data, in: space, selection: choice, now: stamp.at)
        XCTAssertEqual(again.changes, 0)
        let other = try await store.switchShownSpace(owner: .account("alex"), id: "studio")
        try await store.installRestoreSession(accountID: "alex", membership: .trainer(spaceID: "studio", personal: false), in: other)
        let rows: JSON = ["programs": .array([["id": "studio-program", "name": "A", "weeks": 1, "isTemplate": false, "updatedAt": 5]])]
        let wrong = try file(rows, id: "other", role: "trainer")
        await expect(RoleRestoreError.denied("switch to test (client) to restore it")) {
            _ = try await store.previewRoleRestore(wrong, in: other, selection: choice, now: stamp.at)
        }
        let same = try file(rows, id: "studio", role: "trainer")
        let training = try await store.previewRoleRestore(same, in: other, selection: choice, now: stamp.at)
        XCTAssertFalse(training.asClient)
        let restored = try await store.confirmRoleRestore(training, confirmedOwner: "alex", selection: choice, stamp)
        XCTAssertEqual(restored, 1)
        try await store.command(in: other) { tx in
            XCTAssertNotNil(try tx.record(.programs, id: "studio-program"))
            XCTAssertNotNil(try tx.record(.accountSettings, id: "settings"))
            XCTAssertNil(try tx.record(.setLogs, id: "c-log"))
        }
    }
}
