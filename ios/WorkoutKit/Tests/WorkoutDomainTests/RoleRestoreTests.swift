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
            if !account { try await checkRepeatAndSaveReplay("client", store, data, preview, merged: n) }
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
        try await checkRepeatAndSaveReplay("one-offs", store, bytes, preview, merged: n)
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
        try await checkRepeatAndSaveReplay("personal", store, data, own, merged: n, initial: raw["account"])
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

extension PhoneBackupTests {
    func testRoleConfirmationBindsGrantOwnerChoiceAndRevision() async throws {
        let space = coach
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url, initialSpace: space)
        let data = try Fixture.load("backup-server-v1").actions[5]["result"].jsonData()
        let selection = RestoreSelection.section(1, includeAccount: true)
        func review() async throws -> RoleRestorePreview {
            try await store.previewRoleRestore(data, in: space, selection: selection, now: stamp.at)
        }
        await expect(RoleRestoreError.noSession) { _ = try await review() }
        await expect(RoleRestoreError.wrongAccount) {
            try await store.installRestoreSession(accountID: "eve", membership: client, in: space)
        }
        for invalid in [RestoreMembership.awaitingFirstSpace, .client(spaceID: "other"), .trainer(spaceID: "other", personal: true)] {
            await expect(RoleRestoreError.wrongMembership) {
                try await store.installRestoreSession(accountID: "alex", membership: invalid, in: space)
            }
        }
        try await store.installRestoreSession(accountID: "alex", membership: client, in: space)
        let preview = try await review()
        for wrong in ["", "eve"] {
            await expect(RoleRestoreError.wrongAccount) {
                _ = try await store.confirmRoleRestore(preview, confirmedOwner: wrong, selection: selection, stamp)
            }
        }
        for wrong in [RestoreSelection.accountOnly, .section(1, includeAccount: false), .section(0, includeAccount: true)] {
            await expect(RoleRestoreError.confirmationMismatch) {
                _ = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: wrong, stamp)
            }
        }
        await store.revokeRestoreSession()
        await expect(RoleRestoreError.noSession) {
            _ = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: selection, stamp)
        }
        // Same account, space, generation and version. A new grant is still
        // a different authority, whether or not its role has changed.
        for grant in [RestoreMembership.trainer(spaceID: space.id, personal: false), client] {
            try await store.installRestoreSession(accountID: "alex", membership: grant, in: space)
            await expect(PhoneBackupError.stalePreview) {
                _ = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: selection, stamp)
            }
        }
        let otherWriter = try WorkoutStore(url: temporaryURL(), initialSpace: space)
        try await otherWriter.installRestoreSession(accountID: "alex", membership: client, in: space)
        await expect(PhoneBackupError.stalePreview) {
            _ = try await otherWriter.confirmRoleRestore(preview, confirmedOwner: "alex", selection: selection, stamp)
        }
        let db = try Database(url: url, readOnly: true)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 0)
        XCTAssertEqual(try db.integer("SELECT version FROM shown_space"), 0)
        let old = try await review()
        try await store.command(in: space) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "lb", "updatedAt": 1_800_000_000_000])
        }
        await expect(PhoneBackupError.stalePreview) {
            _ = try await store.confirmRoleRestore(old, confirmedOwner: "alex", selection: selection, stamp)
        }
        let fresh = try await review()
        XCTAssertEqual(fresh.accountCounts["keptNewer"], 1)
        XCTAssertEqual(fresh.changes, 3)
        let merged = try await store.confirmRoleRestore(fresh, confirmedOwner: "alex", selection: selection, stamp)
        XCTAssertEqual(merged, 3)
        XCTAssertEqual(try db.integer("SELECT pending FROM records WHERE id = 'settings'"), 1)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE pending = 2"), 3)
    }

    func testRoleSpaceAndOwnerIsolationAcrossSwitchAndReturn() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let bytes = try Fixture.load("backup-server-v1").actions[5]["result"].jsonData()
        let choice = RestoreSelection.section(1, includeAccount: true)
        await expect(RoleRestoreError.wrongAccount) {
            try await store.installRestoreSession(accountID: "alex", membership: .awaitingFirstSpace, in: .local)
        }
        await expect(PhoneBackupError.unsupportedSource) {
            _ = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: stamp.at)
        }
        let otherAccount = try await store.switchShownSpace(owner: .account("eve"), id: coach.id)
        try await store.command(in: otherAccount) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "lb", "updatedAt": 1])
            try tx.write(.setLogs, ["id": "c-log", "deletedAt": 9, "updatedAt": 9])
        }
        let otherSpace = try await store.switchShownSpace(owner: coach.owner, id: "other")
        try await store.command(in: otherSpace) { tx in
            try tx.write(.setLogs, ["id": "c-log", "deletedAt": 8, "updatedAt": 8])
        }
        let space = try await store.switchShownSpace(owner: coach.owner, id: coach.id)
        try await store.installRestoreSession(accountID: "alex", membership: client, in: space)
        let old = try await store.previewRoleRestore(bytes, in: space, selection: choice, now: stamp.at)
        XCTAssertEqual(old.changes, 4)
        await expect(PhoneBackupError.unsupportedDestination) {
            _ = try await store.exportPhoneBackup(in: space, at: stamp.at)
        }
        let phone = try BackupRules.phoneSnapshot([:], at: stamp.at).jsonData()
        await expect(PhoneBackupError.unsupportedDestination) {
            _ = try await store.previewPhoneRestore(phone, in: space, includeAccount: false, now: stamp.at)
        }
        let changed = try await store.switchShownSpace(owner: otherAccount.owner, id: coach.id)
        await expect(RoleRestoreError.noSession) {
            _ = try await store.confirmRoleRestore(old, confirmedOwner: "alex", selection: choice, stamp)
        }
        try await store.installRestoreSession(accountID: "eve", membership: client, in: changed)
        await expect(StoreError.wrongSpace) {
            _ = try await store.confirmRoleRestore(old, confirmedOwner: "alex", selection: choice, stamp)
        }
        let back = try await store.switchShownSpace(owner: coach.owner, id: coach.id)
        try await store.installRestoreSession(accountID: "alex", membership: client, in: back)
        await expect(StoreError.wrongSpace) {
            _ = try await store.confirmRoleRestore(old, confirmedOwner: "alex", selection: choice, stamp)
        }
        let fresh = try await store.previewRoleRestore(bytes, in: back, selection: choice, now: stamp.at)
        let merged = try await store.confirmRoleRestore(fresh, confirmedOwner: "alex", selection: choice, stamp)
        XCTAssertEqual(merged, 4)
        try await store.command(in: back) { tx in
            XCTAssertEqual(try tx.record(.setLogs, id: "c-log")?.updatedAt, 2)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE owner = 'anonymous'"), 0)
        }
        let previous = try await store.switchShownSpace(owner: otherSpace.owner, id: otherSpace.id)
        try await store.command(in: previous) { tx in
            XCTAssertEqual(try tx.record(.setLogs, id: "c-log")?.updatedAt, 8)
            XCTAssertNotNil(try tx.record(.accountSettings, id: "settings"))
        }
        let eve = try await store.switchShownSpace(owner: otherAccount.owner, id: otherAccount.id)
        try await store.command(in: eve) { tx in
            XCTAssertEqual(try tx.record(.setLogs, id: "c-log")?.updatedAt, 9)
            XCTAssertEqual(try tx.record(.accountSettings, id: "settings")?.updatedAt, 1)
        }
    }

    func testRoleNoShownSpaceAndAccountOnlyNeverImplicitlyRedirect() async throws {
        let staging = ShownSpace(owner: .account("alex"), id: ShownSpace.local.id)
        let store = try WorkoutStore(url: temporaryURL(), initialSpace: staging)
        try await store.installRestoreSession(accountID: "alex", membership: .awaitingFirstSpace, in: staging)
        let data = try file(["setLogs": .array([log("e")])], account: ["accountSettings": .array([["id": "a", "updatedAt": 1]])])
        await expect(RoleRestoreError.denied("switch to it first: this phone isn’t showing any programs yet")) {
            _ = try await store.previewRoleRestore(data, in: staging, selection: .section(0, includeAccount: true), now: stamp.at)
        }
        let account = try await store.previewRoleRestore(data, in: staging, selection: .accountOnly, now: stamp.at)
        XCTAssertEqual(account.changes, 1)
        let n = try await store.confirmRoleRestore(account, confirmedOwner: "alex", selection: .accountOnly, stamp)
        XCTAssertEqual(n, 1)
        let phone = try Fixture.load("backup-phone-v1").actions[0]["result"].jsonData()
        let choice = RestoreSelection.section(0, includeAccount: false)
        let mine = try await store.previewRoleRestore(phone, in: staging, selection: choice, now: stamp.at)
        XCTAssertEqual(mine.changes, 56)
        let puts = try await store.confirmRoleRestore(mine, confirmedOwner: "alex", selection: choice, stamp)
        XCTAssertEqual(puts, 56)
        try await store.command(in: staging) { tx in
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE owner = 'anonymous'"), 0)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE record_set = 'account'"), 1)
            XCTAssertNil(try tx.record(.setLogs, id: "log"))
        }
    }

    func testRoleLoadingAndRunningWorkoutBlockPreviewAndConfirmation() async throws {
        let store = try WorkoutStore(url: temporaryURL(), initialSpace: coach)
        try await store.installRestoreSession(accountID: "alex", membership: client, in: coach)
        let bytes = try file(["setLogs": .array([log("e")])])
        let choice = RestoreSelection.section(0, includeAccount: false)
        for loading in [true, false] {
            let preview = try await store.previewRoleRestore(bytes, in: coach, selection: choice, now: stamp.at)
            try await store.command(in: coach) { tx in
                if loading { try tx.setLoadingMarker(Data([1])) }
                else { try tx.setActiveSession(Data([1])) }
            }
            let error = loading ? PhoneBackupError.loading : .workoutInProgress
            await expect(error) {
                _ = try await store.previewRoleRestore(bytes, in: coach, selection: choice, now: stamp.at)
            }
            await expect(error) {
                _ = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: choice, stamp)
            }
            try await store.command(in: coach) { tx in
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 0)
                if loading { try tx.setLoadingMarker(nil) }
                else { try tx.setActiveSession(nil) }
            }
        }
    }
}

extension PhoneBackupTests {
    func testRoleOneOffStructureCannotReplaceTrainerRowsWithMatchingIDs() async throws {
        let store = try WorkoutStore(url: temporaryURL(), initialSpace: coach)
        try await store.installRestoreSession(accountID: "alex", membership: client, in: coach)
        let local = slotRows("e")
        try await store.command(in: coach) { tx in
            for (kind, list) in local { for row in list { try tx.write(kind, row) } }
        }
        var rows = JSON.Fields()
        for (kind, list) in local {
            let original = try XCTUnwrap(list.first)
            var copy = try XCTUnwrap(original.fields)
            copy["updatedAt"] = 10
            if kind == .programs { copy["id"] = "one-offs" }
            else { copy["programId"] = "one-offs" }
            var items: [JSON] = [.object(copy)]
            if kind != .programs {
                copy["id"] = .string("oo-" + kind.rawValue)
                if kind == .exercises { copy["dayId"] = "oo-days" }
                if kind == .setPlans {
                    copy["exerciseId"] = "oo-exercises"
                    copy["id"] = "oo-exercises:w1:s1"
                    copy["deletedAt"] = nil
                    copy["goalReps"] = 8
                }
                items.append(.object(copy))
            }
            rows[kind.rawValue] = .array(items)
        }
        rows["exerciseNotes"] = .array([["id": "note", "programId": "none", "exerciseId": "x", "text": "mine", "week": 1, "updatedAt": 8]])
        rows["noteReplies"] = .array([["id": "reply", "programId": "one-offs", "exerciseId": "x", "text": "reply", "week": 1, "updatedAt": 8]])
        rows["workouts"] = .array([
            ["id": "finished", "programId": "none", "dayId": "d", "week": 1, "startedAt": 1, "endedAt": 2, "activeMs": 1, "updatedAt": 4],
            ["id": "invalid", "updatedAt": 3],
        ])
        rows["futureKind"] = .array([["id": "unknown"]])
        let data = try file(.object(rows))
        let selection = RestoreSelection.section(0, includeAccount: false)
        for changes in [6, 0] {
            let preview = try await store.previewRoleRestore(data, in: coach, selection: selection, now: stamp.at)
            XCTAssertEqual(preview.skipped, ["unknownKind": 1, "invalid": 1, "tooLarge": 0, "future": 0])
            XCTAssertEqual(preview.spaceCounts["trainers"], 4)
            XCTAssertEqual(preview.changes, changes)
            let n = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: selection, stamp)
            XCTAssertEqual(n, changes)
        }
        try await store.command(in: coach) { tx in
            for (kind, list) in local {
                let original = try XCTUnwrap(list.first)
                let kept = try XCTUnwrap(tx.record(kind, key: original.id))
                XCTAssertEqual(try JSON(json: Data(kept.payload.utf8)), original)
                XCTAssertEqual(kept.pending, 1)
            }
            XCTAssertEqual(try tx.record(.setPlans, id: "oo-exercises:w1:s1")?.pending, 2)
            XCTAssertNil(try tx.record(.noteReplies, id: "reply"))
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE pending = 2"), 6)
        }
    }

    func testRoleCancelledAndInterruptedClientRegenerationRollBackThenRetry() async throws {
        struct CancelOnDraw: IDSource {
            let counter: Counter
            func nextID() -> String {
                withUnsafeCurrentTask { $0?.cancel() }
                return counter.nextID()
            }
        }
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url, initialSpace: coach)
        try await store.installRestoreSession(accountID: "alex", membership: client, in: coach)
        let local = slotRows("e")
        try await store.command(in: coach) { tx in
            for (kind, list) in local { for row in list { try tx.write(kind, row) } }
            try tx.settle(.programs, id: "p", pending: 1, refused: "keep")
        }
        let records: JSON = [
            "programs": .array([["id": "p", "updatedAt": 20, "deletedAt": 20]]),
            "setPlans": .array([["id": "e:w1:s1", "exerciseId": "e", "programId": "p", "week": 1,
                                 "setNumber": 1, "goalReps": 99, "updatedAt": 20]]),
            "setLogs": .array([log("e")]),
        ]
        let data = try file(records, account: ["accountSettings": .array([["id": "a", "updatedAt": 8]])])
        let selection = RestoreSelection.section(0, includeAccount: true)
        let review = try await store.previewRoleRestore(data, in: coach, selection: selection, now: 100)
        XCTAssertEqual(review.spaceCounts["trainers"], 2)
        XCTAssertEqual(review.changes, 2)
        let reader = try Database(url: url, readOnly: true)
        func unchanged() throws {
            XCTAssertEqual(try reader.integer("SELECT version FROM shown_space"), 1)
            XCTAssertEqual(try reader.integer("SELECT count(*) FROM records"), 4)
            XCTAssertEqual(try reader.integer("SELECT count(*) FROM records WHERE pending = 1"), 3)
            XCTAssertEqual(try reader.integer("SELECT count(*) FROM records WHERE refused = 'keep'"), 1)
        }

        // Only the incoming live log can make regeneration request a fresh ID.
        let counter = Counter(offset: 0)
        let cancelled = Task {
            try await store.confirmRoleRestore(review, confirmedOwner: "alex", selection: selection,
                                               TrainingWrite(at: 100, ids: CancelOnDraw(counter: counter)))
        }
        do {
            _ = try await cancelled.value
            XCTFail("Committed cancelled restore")
        } catch is CancellationError {}
        XCTAssertEqual(counter.drawn.count, 1)
        try unchanged()
        try await store.withWriter { db in
            try db.execute("""
                CREATE TEMP TRIGGER interrupt_client_restore BEFORE INSERT ON records
                WHEN NEW.kind = 'setPlans' AND EXISTS (SELECT 1 FROM records WHERE kind = 'accountSettings')
                BEGIN SELECT RAISE(ABORT, 'interrupted client regeneration'); END
                """)
        }
        do {
            _ = try await store.confirmRoleRestore(review, confirmedOwner: "alex", selection: selection, stamp)
            XCTFail("Expected rollback")
        } catch StoreError.sqlite(_, _, let detail) {
            XCTAssertEqual(detail, "interrupted client regeneration")
        }
        try unchanged()
        try await store.withWriter { try $0.execute("DROP TRIGGER interrupt_client_restore") }
        let ids = Counter(offset: 10)
        let n = try await store.confirmRoleRestore(review, confirmedOwner: "alex", selection: selection, TrainingWrite(at: 100, ids: ids))
        XCTAssertEqual(n, 2)
        let initial = JSON.object(Dictionary(uniqueKeysWithValues: local.map { (RecordKey($0.key.rawValue), JSON.array($0.value)) }))
        try await checkRepeatAndSaveReplay("regenerate", store, data, review, merged: n,
                                           initial: initial, at: 100, generated: ids.drawn.first)
        XCTAssertEqual(try reader.integer("SELECT version FROM shown_space"), 2)
        XCTAssertEqual(try reader.integer("SELECT count(*) FROM records WHERE pending = 2"), 3)
        try await store.command(in: coach) { tx in
            XCTAssertEqual(try tx.record(.programs, id: "p")?.refused, "keep")
            XCTAssertEqual(try tx.record(.setPlans, id: "e:w1:s1")?.deletedAt, 2)
            let fresh = try XCTUnwrap(tx.record(.setPlans, id: XCTUnwrap(ids.drawn.first)))
            XCTAssertEqual(try JSON(json: Data(fresh.payload.utf8))["goalReps"], 8)
            XCTAssertEqual(fresh.pending, 2)
        }
    }

    func testRoleDeletedCountsAndExactAccountIdentity() async throws {
        let owner = "caf\u{00E9}"
        let lookalike = "cafe\u{0301}"
        let space = ShownSpace(owner: .account(owner), id: coach.id)
        let store = try WorkoutStore(url: temporaryURL(), initialSpace: space)
        await expect(RoleRestoreError.wrongAccount) {
            try await store.installRestoreSession(accountID: lookalike, membership: client, in: space)
        }
        try await store.installRestoreSession(accountID: owner, membership: client, in: space)
        try await store.command(in: space) { tx in
            try tx.write(.accountSettings, ["id": "a", "updatedAt": 1, "deletedAt": 1])
            try tx.write(.accountSettings, ["id": "b", "updatedAt": 1])
        }
        let data = try file([:], account: ["accountSettings": .array([
            ["id": "a", "updatedAt": 2, "deletedAt": 2],
            ["id": "b", "updatedAt": 2, "deletedAt": 2],
            ["id": "c", "updatedAt": 2, "deletedAt": 2],
        ])])
        let preview = try await store.previewRoleRestore(data, in: space, selection: .accountOnly, now: stamp.at)
        XCTAssertEqual(preview.accountCounts["updated"], 2)
        XCTAssertEqual(preview.accountCounts["added"], 1)
        XCTAssertEqual(preview.accountCounts["deleted"], 2)
        await expect(RoleRestoreError.wrongAccount) {
            _ = try await store.confirmRoleRestore(preview, confirmedOwner: lookalike, selection: .accountOnly, stamp)
        }
        let count = try await store.confirmRoleRestore(preview, confirmedOwner: owner, selection: .accountOnly, stamp)
        XCTAssertEqual(count, 3)
    }
}

extension PhoneBackupTests {
    // Each synthetic replay has a fresh single-owner database. Include local
    // marks in the snapshot so a no-op cannot dirty or settle a row unnoticed.
    private func capturePass(_ store: WorkoutStore, _ preview: RoleRestorePreview, merged: Int) async throws -> JSON {
        try await store.command(in: preview.destination) { tx -> JSON in
            let rows = try tx.db.rows("SELECT kind, payload, pending, refused FROM records ORDER BY kind, id", []) { row -> JSON in
                ["kind": .string(try XCTUnwrap(row.text(0))), "row": try JSON(json: row.blob(1)),
                 "pending": row.optionalInteger(2).map(JSON.integer) ?? .null,
                 "refused": row.text(3).map(JSON.string) ?? .null]
            }
            return [
                "space": preview.spaceCounts, "account": preview.accountCounts, "skipped": preview.skipped,
                "merged": .integer(Int64(merged)), "revision": .integer(tx.version - 1), "rows": .array(rows),
            ]
        }
    }

    private func checkRepeatAndSaveReplay(_ name: String, _ store: WorkoutStore, _ bytes: Data,
                                          _ preview: RoleRestorePreview, merged: Int, initial: JSON = [:],
                                          at: Int64 = 1_800_000_000_000, generated: String? = nil) async throws {
        XCTAssertEqual(merged, preview.changes)
        let first = try await capturePass(store, preview, merged: merged)
        let again = try await store.previewRoleRestore(bytes, in: preview.destination, selection: preview.selection, now: at)
        XCTAssertEqual(again.changes, 0)
        XCTAssertEqual(again.asClient, preview.asClient)
        let ids = Counter(offset: 100)
        let repeated = try await store.confirmRoleRestore(again, confirmedOwner: "alex", selection: again.selection,
                                                          TrainingWrite(at: at, ids: ids))
        XCTAssertEqual(repeated, 0)
        XCTAssertTrue(ids.drawn.isEmpty)
        let second = try await capturePass(store, again, merged: repeated)
        XCTAssertEqual(second["rows"], first["rows"])
        XCTAssertEqual(second["revision"], first["revision"])
        XCTAssertEqual(second["skipped"], first["skipped"])

        // Only writing a transcript for the web comparison is optional.
        #if os(macOS)
        guard let path = ProcessInfo.processInfo.environment["B3_REPLAY_DIR"],
              case .section(let index, let account) = preview.selection else { return }
        let shown: JSON
        switch preview.membership {
        case .trainer(let id, let personal):
            shown = ["id": .string(id), "role": "trainer", "personal": .bool(personal)]
        case .client(let id):
            shown = ["id": .string(id), "role": "client", "personal": false]
        case .awaitingFirstSpace:
            shown = .null
        }
        let transcript: JSON = [
            "file": try JSON(json: bytes), "index": .integer(Int64(index)), "includeAccount": .bool(account),
            "initial": initial, "now": .integer(at), "generated": generated.map(JSON.string) ?? .null,
            "shown": shown, "asClient": .bool(preview.asClient),
            "passes": .array([first, second]),
        ]
        try transcript.jsonData().write(to: URL(fileURLWithPath: path).appending(path: name + ".json"), options: .withoutOverwriting)
        #endif
    }
}

extension PhoneBackupTests {
    func testRoleCombinedBackupCheckRollsBackClientAndAccountBeforeRetry() async throws {
        let store = try WorkoutStore(url: temporaryURL(), initialSpace: coach)
        try await store.installRestoreSession(accountID: "alex", membership: client, in: coach)
        let data = try file(["setLogs": .array([log("e")])], account: [
            "accountSettings": .array([["id": "a", "updatedAt": 3_600_001]]),
        ])
        let choice = RestoreSelection.section(0, includeAccount: true)
        let preview = try await store.previewRoleRestore(data, in: coach, selection: choice, now: 1)
        do {
            _ = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: choice,
                                                   TrainingWrite(at: 0, ids: Counter(offset: 0)))
            XCTFail("Expected the confirmation clock to block an incomplete backup")
        } catch PhoneBackupError.rowsWouldBeSkipped(let skipped) {
            XCTAssertEqual(skipped["future"], 1)
        }
        try await store.command(in: coach) { tx in
            XCTAssertEqual(tx.version, 1)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 0)
        }
        let count = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: choice, stamp)
        XCTAssertEqual(count, 2)
    }
}

extension PhoneBackupTests {
    private func oneOffWithoutPlan() throws -> Data {
        var records = JSON.Fields()
        for (kind, rows) in slotRows("e") where kind != .setPlans {
            var fields = try XCTUnwrap(rows.first?.fields)
            fields[kind == .programs ? "id" : "programId"] = "one-offs"
            records[kind.rawValue] = .array([.object(fields)])
        }
        return try file(.object(records))
    }

    func testRoleClientOneOffRegenerationChecksSlotOwnershipBeforeReuse() async throws {
        let bytes = try oneOffWithoutPlan()
        let choice = RestoreSelection.section(0, includeAccount: false)
        let slot = "e:w1:s1"
        let unknown: JSON = ["id": .string(slot), "updatedAt": 7, "deletedAt": 7, "extra": "keep"]
        let trainer: JSON = ["id": .string(slot), "programId": "p", "updatedAt": 7, "deletedAt": 7]
        let owned: JSON = ["id": .string(slot), "programId": "one-offs", "updatedAt": 7, "deletedAt": 7]
        let cases: [(JSON?, Bool)] = [(unknown, true), (trainer, true), (owned, false), (nil, false)]
        for (previous, needsFreshID) in cases {
            let store = try WorkoutStore(url: temporaryURL(), initialSpace: coach)
            try await store.installRestoreSession(accountID: "alex", membership: client, in: coach)
            if let previous {
                try await store.command(in: coach) { try $0.write(.setPlans, previous) }
            }
            let ids = Counter(offset: 0)
            let version: Int64 = previous == nil ? 1 : 2
            for expected in [3, 0] {
                let review = try await store.previewRoleRestore(bytes, in: coach, selection: choice, now: 100)
                XCTAssertEqual(review.changes, expected)
                let n = try await store.confirmRoleRestore(review, confirmedOwner: "alex", selection: choice,
                                                           TrainingWrite(at: 100, ids: ids))
                XCTAssertEqual(n, expected)
                XCTAssertEqual(ids.drawn.count, needsFreshID ? 1 : 0)
                try await store.command(in: coach) { tx in
                    XCTAssertEqual(tx.version - 1, version)
                    let plans = try tx.trainingProgram("one-offs").allPlans
                    XCTAssertEqual(plans.count, 1)
                    let plan = try XCTUnwrap(plans.first)
                    XCTAssertEqual(plan.id, RecordKey(ids.drawn.first ?? slot))
                    XCTAssertEqual(plan["goalReps"], 8)
                    XCTAssertEqual(try tx.record(.setPlans, key: plan.id)?.pending, version)
                    if needsFreshID {
                        let preserved = try XCTUnwrap(tx.record(.setPlans, id: slot))
                        XCTAssertEqual(try JSON(json: Data(preserved.payload.utf8)), previous)
                        XCTAssertEqual(preserved.pending, 1)
                    }
                }
            }
        }
    }

    func testRoleClientProtectedSlotNeedsRowBudgetAndRollsBackOnOverflow() async throws {
        let store = try WorkoutStore(url: temporaryURL(), initialSpace: coach)
        try await store.installRestoreSession(accountID: "alex", membership: client, in: coach)
        try await store.command(in: coach) { tx in
            try tx.seedTombstones(.days, count: BackupRules.spaceRows - 4)
            try tx.write(.setPlans, ["id": "e:w1:s1", "updatedAt": 1, "deletedAt": 1])
        }
        let choice = RestoreSelection.section(0, includeAccount: false)
        let preview = try await store.previewRoleRestore(oneOffWithoutPlan(), in: coach, selection: choice, now: 100)
        let ids = Counter(offset: 0)
        await expect(PhoneBackupError.tooManyRows(.space)) {
            _ = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: choice,
                                                   TrainingWrite(at: 100, ids: ids))
        }
        XCTAssertTrue(ids.drawn.isEmpty)
        try await store.command(in: coach) { tx in
            XCTAssertEqual(tx.version - 1, 1)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), Int64(BackupRules.spaceRows - 3))
            XCTAssertEqual(try tx.db.integer("SELECT count(pending) FROM records"), 1)
            let old = try XCTUnwrap(tx.record(.setPlans, id: "e:w1:s1"))
            XCTAssertEqual(old.pending, 1)
            XCTAssertEqual(old.deletedAt, 1)
            XCTAssertNil(try tx.record(.programs, id: "one-offs"))
        }
    }

    func testRoleClientProtectedSlotSkipsCollisionAndRollsBackThenRetries() async throws {
        let store = try WorkoutStore(url: temporaryURL(), initialSpace: coach)
        try await store.installRestoreSession(accountID: "alex", membership: client, in: coach)
        let collision = Counter(offset: 0).nextID()
        try await store.command(in: coach) { tx in
            try tx.write(.setPlans, ["id": "e:w1:s1", "updatedAt": 1, "deletedAt": 1])
            try tx.write(.setPlans, ["id": .string(collision), "programId": "p", "updatedAt": 2, "deletedAt": 2])
        }
        let choice = RestoreSelection.section(0, includeAccount: false)
        let preview = try await store.previewRoleRestore(oneOffWithoutPlan(), in: coach, selection: choice, now: 100)
        try await store.withWriter { db in
            try db.execute("""
                CREATE TEMP TRIGGER fail_fresh AFTER INSERT ON records WHEN NEW.kind = 'setPlans'
                BEGIN SELECT RAISE(ABORT, 'fresh interrupted'); END
                """)
        }
        let ids = Counter(offset: 0)
        do {
            _ = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: choice,
                                                   TrainingWrite(at: 100, ids: ids))
            XCTFail("Expected rollback after the replacement insert")
        } catch StoreError.sqlite(_, _, let reason) {
            XCTAssertEqual(reason, "fresh interrupted")
        }
        XCTAssertEqual(ids.drawn.count, 2)
        try await store.command(in: coach) { tx in
            XCTAssertEqual(tx.version - 1, 1)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 2)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE pending = 1"), 2)
            XCTAssertNil(try tx.record(.programs, id: "one-offs"))
        }
        try await store.withWriter { try $0.execute("DROP TRIGGER fail_fresh") }
        let retry = Counter(offset: 0)
        let n = try await store.confirmRoleRestore(preview, confirmedOwner: "alex", selection: choice,
                                                   TrainingWrite(at: 100, ids: retry))
        XCTAssertEqual(n, 3)
        XCTAssertEqual(retry.drawn, ids.drawn)
        let fresh = try XCTUnwrap(retry.drawn.last)
        try await store.command(in: coach) { tx in
            XCTAssertEqual(tx.version - 1, 2)
            XCTAssertEqual(try tx.record(.setPlans, id: "e:w1:s1")?.pending, 1)
            XCTAssertEqual(try tx.record(.setPlans, id: collision)?.pending, 1)
            XCTAssertEqual(try tx.record(.setPlans, id: collision)?.deletedAt, 2)
            XCTAssertEqual(try tx.record(.setPlans, id: fresh)?.pending, 2)
            XCTAssertEqual(try tx.trainingProgram("one-offs").allPlans.map(\.id), [RecordKey(fresh)])
        }
    }
}
