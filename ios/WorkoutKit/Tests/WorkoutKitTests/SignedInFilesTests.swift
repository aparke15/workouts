import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

/// Backups, program files, sheets and CSV in a signed-in account (#119), over
/// the synthetic provider and record server. Real SQLite, no network. both@
/// has their own programs, a trainer (pat@) and a client (Lee).
final class SignedInFilesTests: XCTestCase {
    private struct IDs: IDSource {
        let counter = OSAllocatedUnfairLock(initialState: 0)
        func nextID() -> String { counter.withLock { $0 += 1; return "file-\($0)" } }
    }

    private struct Phone {
        let store: WorkoutStore
        let account: AccountService
    }

    private let clock = OSAllocatedUnfairLock(initialState: Int64(10_000))
    private let ids = IDs()

    private var now: Int64 { clock.withLock { $0 } }
    private func write() -> TrainingWrite { TrainingWrite(at: clock.withLock { $0 += 10; return $0 }, ids: ids) }

    private func server() -> SyntheticAccountServer {
        SyntheticAccountServer(now: { [clock] in clock.withLock { $0 } })
    }

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func signIn(_ email: String, _ remote: SyntheticAccountServer) async throws -> (Phone, ScopeToken) {
        let folder = try folder()
        let store = try WorkoutStore(url: folder.appending(path: "w.sqlite"))
        let account = AccountService(store: store, environment: .synthetic(remote, folder: folder), stamp: { [clock, ids] in
            TrainingWrite(at: clock.withLock { $0 }, ids: ids)
        })
        _ = await account.start(online: true)
        let sent = try await account.sendCode(to: email, captcha: nil)
        _ = try await account.verify(try XCTUnwrap(sent.attempt).id, code: SyntheticAccountServer.code, captcha: nil)
        let ready = await account.sync(online: true)
        return (Phone(store: store, account: account), try XCTUnwrap(ready.trainingScope))
    }

    private func open(_ space: String, _ phone: Phone, from scope: ScopeToken) async throws -> ScopeToken {
        let next = try await phone.account.request(.switchSpace(space), from: scope, online: true)
        return try XCTUnwrap(next.trainingScope)
    }

    private func log(_ id: String, _ program: String, _ phone: Phone, _ scope: ScopeToken) async throws {
        let stamp = write()
        try await phone.account.perform(in: scope) { tx in
            try tx.write(.setLogs, ["id": .string(id), "programId": .string(program), "setPlanId": "elsewhere",
                                    "exerciseId": .string(program + "-row"), "week": 1, "done": true,
                                    "actualWeight": 20, "date": .integer(stamp.at), "updatedAt": .integer(stamp.at)])
        }
    }

    /// A row on the server that no phone here wrote.
    private func peer(_ remote: SyntheticAccountServer, _ space: String, _ kind: RecordKind, _ row: RecordValue) throws {
        let data = String(decoding: try row.jsonData(), as: UTF8.self)
        remote.mutate { current in
            current.revision += 1
            current.rows.removeAll { $0.space == space && $0.kind == kind.rawValue && $0.id == row.id.string }
            current.rows.append(.init(set: "space", owner: "", space: space, kind: kind.rawValue,
                                      id: row.id.string ?? "", rev: current.revision, data: data))
        }
    }

    private func section(_ file: RecordValue, _ id: String) throws -> RecordValue {
        try XCTUnwrap(file["spaces"].elements?.first { $0["id"].text == id }, id)
    }

    private func ids(_ rows: RecordValue) -> [String] { (rows.elements ?? []).compactMap { $0["id"].text } }

    private func fails<E: Error & Equatable>(_ expected: E, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("unexpected success", line: line) }
        catch { XCTAssertEqual(error as? E, expected, "\(error)", line: line) }
    }

    private func shown(_ phone: Phone) async throws -> RecordValue {
        let snapshot = await phone.account.snapshot()
        return try XCTUnwrap(snapshot.context?.shownSpace).backupInfo
    }

    private func preview(_ data: Data, _ phone: Phone, _ scope: ScopeToken, section: Int? = nil,
                         account: Bool = true) async throws -> PhoneRestorePreview {
        let file = try BackupFile(data, now: now), info = try await shown(phone)
        return try await phone.account.perform(in: scope) {
            try $0.previewRestore(file, section: section, includeAccount: account, shown: info)
        }
    }

    /// As the app will once SignedInRestore is on.
    private func restore(_ preview: PhoneRestorePreview, _ phone: Phone, _ scope: ScopeToken) async throws -> Int {
        let stamp = write()
        return try await phone.account.perform(in: scope) {
            try $0.confirmRestore(preview, stamp, resolution: nil, signedIn: true).merged
        }
    }

    // MARK: backup from the server

    func testBackupHoldsEverySpaceWithUnsentChangesOnTop() async throws {
        let remote = server()
        let (phone, scope) = try await signIn("both@example.invalid", remote)
        try await log("sent", "program-pat", phone, scope)
        _ = await phone.account.sync(online: true)
        try await log("unsent", "program-pat", phone, scope)
        let body = write()
        try await phone.account.perform(in: scope) { tx in
            try tx.write(.bodyEntries, ["id": "w1", "date": "2026-01-02", "weight": 80, "unit": "kg",
                                        "createdAt": .integer(body.at), "updatedAt": .integer(body.at)])
        }
        // Structure of a program this client never trained in is the trainer's.
        try peer(remote, "space-pat", .programs, ["id": "other", "name": "Not mine", "weeks": 1, "isTemplate": false, "updatedAt": 10])
        let before = try await phone.account.perform(in: scope) { try ($0.version, $0.syncBacklog().pending) }
        let seen = OSAllocatedUnfairLock(initialState: [AccountBackup.Progress]())
        let made = try await phone.account.backup(in: scope, online: true, at: now) { step in seen.withLock { $0.append(step) } }
        let after = try await phone.account.perform(in: scope) { try ($0.version, $0.syncBacklog().pending) }
        XCTAssertEqual(before.0, after.0, "a backup writes nothing")
        XCTAssertEqual(before.1, after.1)
        XCTAssertEqual(made.source, .server)

        let file = try RecordValue(json: made.data)
        XCTAssertEqual(file["source"], "server")
        XCTAssertEqual(ids(file["spaces"]), ["space-both", "space-lee", "space-pat"], "own, clients, trainers")
        XCTAssertEqual(file["spaces"].elements?.map { $0["role"].text }, ["trainer", "trainer", "client"])
        XCTAssertEqual(file["spaces"].elements?.map { $0["personal"] == true }, [true, false, false])
        let pat = try section(file, "space-pat")["records"]
        XCTAssertEqual(ids(pat["setLogs"]), ["sent", "unsent"])
        XCTAssertEqual(ids(pat["programs"]), ["program-pat"])
        XCTAssertEqual(ids(try section(file, "space-lee")["records"]["programs"]), ["program-lee"])
        XCTAssertEqual(ids(file["account"]["bodyEntries"]), ["w1"])
        XCTAssertFalse(String(decoding: made.data, as: UTF8.self).contains("@example"), "no emails in a file")
        let steps = seen.withLock { $0 }
        XCTAssertEqual(steps.first?.space, 1)
        XCTAssertEqual(steps.last?.space, 4)
        XCTAssertEqual(steps.last?.spaces, 3)
    }

    func testBackupReadsPagesOnceAndKeepsAnEditSentMeanwhile() async throws {
        let remote = server()
        let (phone, scope) = try await signIn("both@example.invalid", remote)
        for n in 1...1_500 {
            try peer(remote, "space-lee", .setLogs, [
                "id": .string("bulk-\(n)"), "programId": "program-lee", "setPlanId": "x", "exerciseId": "program-lee-row",
                "week": 1, "done": true, "date": 5, "updatedAt": 5])
        }
        try await log("racing", "program-pat", phone, scope)
        let account = phone.account, at = now
        var hold = remote.holdNextBackupPage()
        let task = Task { try await account.backup(in: scope, online: true, at: at) }
        // both: a page and the empty one. Lee: two pages and the empty one. Pat: a page, then the empty one.
        for page in 1...7 {
            await hold.arrived.wait()
            // Lee's program was on the first page. It comes again with a newer revision.
            if page == 3 { remote.peerRename(space: "space-lee", program: "program-lee", name: "Renamed", at: 9_000) }
            // The last page of the shown space is on its way back without this edit.
            if page == 7 {
                let sent = await account.sync(online: true)
                XCTAssertEqual(sent.pending, 0)
            }
            let next = remote.holdNextBackupPage()
            hold.release.open()
            hold = next
        }
        hold.release.open()
        let made = try await task.value
        let file = try RecordValue(json: made.data)
        let lee = try section(file, "space-lee")["records"]
        XCTAssertEqual(lee["setLogs"].elements?.count, 1_500)
        XCTAssertEqual(lee["programs"].elements?.map { $0["name"].text }, ["Renamed"])
        XCTAssertEqual(ids(try section(file, "space-pat")["records"]["setLogs"]), ["racing"])
    }

    // MARK: no connection

    func testBackupWithoutAConnectionSaysSoAndHoldsThePhone() async throws {
        for drop in ["device", "server", "halfway"] {
            let remote = server()
            let (phone, scope) = try await signIn("both@example.invalid", remote)
            try await log("unsent", "program-pat", phone, scope)
            if drop == "server" { remote.setOnline(false) }
            if drop == "halfway" { remote.dropConnection(afterSpacePulls: 3) }
            let made = try await phone.account.backup(in: scope, online: drop != "device", at: now)
            XCTAssertEqual(made.source, .phone(.offline, space: "Training with pat@example.invalid"), drop)
            let file = try RecordValue(json: made.data)
            XCTAssertEqual(file["source"], "phone")
            XCTAssertEqual(ids(file["spaces"]), ["space-pat"], drop)
            XCTAssertEqual(ids(try section(file, "space-pat")["records"]["setLogs"]), ["unsent"])
        }
        let remote = server()
        let (phone, scope) = try await signIn("a@example.invalid", remote)
        remote.expireRecords(true)
        let made = try await phone.account.backup(in: scope, online: true, at: now)
        XCTAssertEqual(made.source, .phone(.unavailable, space: "My programs"), "a server problem isn't called offline")
    }

    /// The next sync takes the space off the phone, so this may be the last chance to keep it.
    func testBackupKeepsTheShownSpaceAfterItsTrainerRemovedTheClient() async throws {
        let remote = server()
        let (phone, scope) = try await signIn("both@example.invalid", remote)
        try peer(remote, "space-pat", .programs, ["id": "other", "name": "Not mine", "weeks": 1, "isTemplate": false, "updatedAt": 10])
        try await log("sent", "program-pat", phone, scope)
        _ = await phone.account.sync(online: true)
        try await log("unsent", "program-pat", phone, scope)
        let here = try await phone.account.perform(in: scope) { try $0.record(.programs, id: "other") }
        XCTAssertNotNil(here, "the trainer's other program is on this phone")
        remote.removeMembership("both@example.invalid", space: "space-pat")

        let made = try await phone.account.backup(in: scope, online: true, at: now)
        XCTAssertEqual(made.source, .server)
        let file = try RecordValue(json: made.data)
        XCTAssertEqual(ids(file["spaces"]), ["space-both", "space-lee", "space-pat"], "the server's spaces, then this phone's")
        let pat = try section(file, "space-pat")
        XCTAssertEqual(pat["role"], "client")
        XCTAssertEqual(ids(pat["records"]["setLogs"]).sorted(), ["sent", "unsent"])
        XCTAssertEqual(ids(pat["records"]["programs"]), ["program-pat"], "only the client's own training")
        XCTAssertEqual(ids(try section(file, "space-both")["records"]["programs"]), ["program-both"])
    }

    // MARK: stopped halfway

    func testBackupStopsWhenTheSpaceOrAccountChangesHalfway() async throws {
        for change in ["switch", "sign out", "removed", "shown removed", "cancel"] {
            let remote = server()
            let (phone, scope) = try await signIn("both@example.invalid", remote)
            let hold = remote.holdNextBackupPage(), account = phone.account, at = now
            let task = Task { try await account.backup(in: scope, online: true, at: at) }
            await hold.arrived.wait()
            switch change {
            case "switch": _ = try await open("space-both", phone, from: scope)
            case "sign out": _ = try await account.signOut(discardUnsent: false, online: true)
            // Lee's space now reads as empty. The file must not pretend it is.
            case "removed": remote.removeMembership("both@example.invalid", space: "space-lee")
            case "shown removed": remote.removeMembership("both@example.invalid", space: "space-pat")
            default: task.cancel()
            }
            hold.release.open()
            do {
                _ = try await task.value
                XCTFail("made a file after \(change)")
            } catch is CancellationError {
                XCTAssertEqual(change, "cancel")
            } catch {
                XCTAssertEqual(error as? AccountError, .scopeChanged, change)
            }
        }
    }

    func testBackupWaitsForTheWorkoutInProgress() async throws {
        let remote = server()
        let (phone, scope) = try await signIn("a@example.invalid", remote)
        try await phone.account.perform(in: scope) { try $0.setActiveSession(Data([1])) }
        for online in [true, false] {
            await fails(PhoneBackupError.workoutInProgress) {
                _ = try await phone.account.backup(in: scope, online: online, at: self.now)
            }
        }
    }

    // MARK: program files, sheets and CSV

    private func programFile(_ phone: Phone, _ scope: ScopeToken) async throws -> Data {
        let at = now
        return try await phone.account.perform(in: scope) { tx in
            try tx.exportProgram(try XCTUnwrap(tx.programFiles().first), at: at)
        }
    }

    func testProgramFilesGoIntoTheShownSpaceOnly() async throws {
        let remote = server()
        let (phone, first) = try await signIn("both@example.invalid", remote)
        // A client can take their training with them, and can't add a program.
        let bytes = try await programFile(phone, first)
        let file = try ProgramFile(bytes)
        await fails(ProgramPermissionError.trainerOnly) {
            _ = try await phone.account.perform(in: first) { try $0.previewProgramImport(file) }
        }

        let lee = try await open("space-lee", phone, from: first)
        let review = try await phone.account.perform(in: lee) { try $0.previewProgramImport(file) }
        // Another device's change arrives between the review and the tap.
        remote.peerRename(space: "space-lee", program: "program-lee", name: "Renamed", at: 9_000)
        _ = await phone.account.sync(online: true)
        let stamp = write()
        let result = try await phone.account.perform(in: lee) { try $0.confirmProgramImport(review, stamp) }
        XCTAssertEqual(result.entries.count, 2)
        _ = await phone.account.sync(online: true)
        XCTAssertEqual(remote.rows(in: "space-lee").filter { $0.kind == "programs" }.count, 2)
        XCTAssertEqual(remote.rows(in: "space-pat").filter { $0.kind == "programs" }.count, 1)

        // A review never follows the person into another space.
        let late = try await phone.account.perform(in: lee) { try $0.previewProgramImport(file) }
        let entry = try XCTUnwrap(result.entries.first)
        let own = try await open("space-both", phone, from: lee)
        let other = write(), at = now
        await fails(AccountError.scopeChanged) { _ = try await phone.account.perform(in: own) { try $0.confirmProgramImport(late, other) } }
        await fails(AccountError.scopeChanged) { _ = try await phone.account.perform(in: own) { try $0.exportProgram(entry, at: at) } }
        await fails(AccountError.scopeChanged) { _ = try await phone.account.perform(in: lee) { try $0.confirmProgramImport(late, other) } }
        XCTAssertEqual(remote.rows(in: "space-both").filter { $0.kind == "programs" }.count, 1)
    }

    func testSetsExportCoversTheShownSpaceForClientsToo() async throws {
        let remote = server()
        let (phone, scope) = try await signIn("both@example.invalid", remote)
        try await log("mine", "program-pat", phone, scope)
        let text = try await phone.account.perform(in: scope) { try $0.exportSets(calendar: Calendar(identifier: .gregorian)) }
        XCTAssertTrue(try XCTUnwrap(text).contains("Pat plan"))
        let own = try await open("space-both", phone, from: scope)
        let none = try await phone.account.perform(in: own) { try $0.exportSets(calendar: Calendar(identifier: .gregorian)) }
        XCTAssertNil(none, "nothing is logged in this space")
    }

    // MARK: restore, built and off

    func testSignedInRestoreIsOff() async throws {
        XCTAssertFalse(SignedInRestore.isEnabled)
        let remote = server()
        let (phone, scope) = try await signIn("a@example.invalid", remote)
        let data = try await phone.account.backup(in: scope, online: true, at: now).data
        let review = try await preview(data, phone, scope), stamp = write()
        await fails(PhoneBackupError.unsupportedDestination) {
            _ = try await phone.account.perform(in: scope) { try $0.confirmRestore(review, stamp) }
        }
    }

    func testRestoreMergesOnceAndNeverRevivesDeletedRecords() async throws {
        let remote = server()
        let (phone, scope) = try await signIn("a@example.invalid", remote)
        for id in ["kept", "deleted"] { try await log(id, "program-a", phone, scope) }
        _ = await phone.account.sync(online: true)
        let data = try await phone.account.backup(in: scope, online: true, at: now).data
        // Deleted on another device after the backup, and not pulled here yet.
        let at = write().at
        try peer(remote, "space-a", .setLogs, [
            "id": "deleted", "programId": "program-a", "setPlanId": "elsewhere", "exerciseId": "program-a-row", "week": 1,
            "done": true, "date": .integer(at), "updatedAt": .integer(at), "deletedAt": .integer(at)])

        // A second phone, where both logs are missing.
        let (second, there) = try await signIn("a@example.invalid", remote)
        let review = try await preview(data, second, there)
        XCTAssertEqual(review.section, 0)
        XCTAssertEqual(review.changes, 0, "everything in the file is here, or newer here")

        // An interrupted restore changes nothing. The same review still works.
        struct Stop: Error {}
        let (third, scope3) = try await signIn("a@example.invalid", remote)
        try await third.store.withWriter { db in try db.execute("DELETE FROM records WHERE kind = 'setLogs'") }
        let again = try await preview(data, third, scope3), stamp = write()
        XCTAssertEqual(again.changes, 2)
        do {
            try await third.account.perform(in: scope3) { tx in
                _ = try tx.confirmRestore(again, stamp, resolution: nil, signedIn: true)
                throw Stop()
            }
            XCTFail("unexpected success")
        } catch is Stop {}
        let left = try await third.account.perform(in: scope3) { try $0.liveRows(.setLogs, program: "program-a").count }
        XCTAssertEqual(left, 0)
        let merged = try await restore(again, third, scope3)
        XCTAssertEqual(merged, 2)
        await fails(PhoneBackupError.stalePreview) { _ = try await self.restore(again, third, scope3) }
        let settled = await third.account.sync(online: true)
        XCTAssertEqual(settled.activity, .idle, "a restore leaves sync working")
        XCTAssertEqual(settled.pending, 0)
        let logs = try remote.rows(in: "space-a").filter { $0.kind == "setLogs" }.map { try RecordValue(json: Data($0.data.utf8)) }
        XCTAssertEqual(logs.count, 2)
        XCTAssertEqual(logs.filter { $0["deletedAt"] == .null }.map { $0["id"].text }, ["kept"])
        let live = try await third.account.perform(in: scope3) { try $0.liveRows(.setLogs, program: "program-a").map { $0["id"].text } }
        XCTAssertEqual(live, ["kept"])
        let twice = try await preview(data, third, scope3)
        XCTAssertEqual(twice.changes, 0)
    }

    func testRestoreOffersTheSectionsWebDoesAndChecksTheAccount() async throws {
        let remote = server()
        let (phone, inPat) = try await signIn("both@example.invalid", remote)
        try await log("mine", "program-pat", phone, inPat)
        _ = await phone.account.sync(online: true)
        let data = try await phone.account.backup(in: inPat, online: true, at: now).data
        // The client's own section, and only that one, while the trainer's space is shown.
        let review = try await preview(data, phone, inPat)
        XCTAssertEqual(review.sections.map(\.label), ["my programs", "Lee (client)", "training with your trainer"])
        XCTAssertEqual(review.section, 2)
        XCTAssertEqual(review.sections.map { $0.refusal == nil }, [false, false, true])
        await fails(PhoneBackupError.unsupportedSource) { _ = try await self.preview(data, phone, inPat, section: 0) }

        let lee = try await open("space-lee", phone, from: inPat)
        let inLee = try await preview(data, phone, lee)
        XCTAssertEqual(inLee.section, 1)
        XCTAssertEqual(inLee.sections.map { $0.refusal == nil }, [false, true, false])
        await fails(AccountError.scopeChanged) { _ = try await self.restore(review, phone, lee) }

        // Signed out and in as someone else: the old review is worth nothing.
        _ = try await phone.account.signOut(discardUnsent: false, online: true)
        await fails(AccountError.scopeChanged) { _ = try await self.restore(inLee, phone, lee) }
        let sent = try await phone.account.sendCode(to: "client@example.invalid", captcha: nil)
        _ = try await phone.account.verify(try XCTUnwrap(sent.attempt).id, code: SyntheticAccountServer.code, captcha: nil)
        let ready = await phone.account.sync(online: true)
        let other = try XCTUnwrap(ready.trainingScope)
        await fails(AccountError.scopeChanged) { _ = try await self.restore(inLee, phone, other) }
        // Nothing in this file is for the space on screen. Only account records are left.
        let foreign = try JSONReplacing(data, account: ["bodyEntries": .array([
            ["id": "w", "date": "2026-01-02", "weight": 80, "unit": "kg", "createdAt": 1, "updatedAt": 1]])])
        let none = try await preview(foreign, phone, other)
        XCTAssertNil(none.section)
        XCTAssertEqual(none.changes, 1)
        await fails(PhoneBackupError.unsupportedSource) { _ = try await self.preview(data, phone, other) }
    }

    private func JSONReplacing(_ data: Data, account: RecordValue) throws -> Data {
        var fields = try XCTUnwrap(RecordValue(json: data).fields)
        fields["account"] = account
        return try RecordValue.object(fields).jsonData()
    }

    /// A client can bring back only what the server lets a client write.
    func testRestoreAsAClientLeavesTheTrainersPlanAlone() async throws {
        let remote = server()
        let (phone, scope) = try await signIn("client@example.invalid", remote)
        try await log("mine", "program-coach", phone, scope)
        _ = await phone.account.sync(online: true)
        var text = String(decoding: try await phone.account.backup(in: scope, online: true, at: now).data, as: UTF8.self)
        text = text.replacingOccurrences(of: #""name":"Coach plan""#, with: #""name":"Mine now""#)
            .replacingOccurrences(of: #""updatedAt":10"#, with: #""updatedAt":9000"#)
        try await phone.store.withWriter { db in try db.execute("DELETE FROM records WHERE kind = 'setLogs'") }
        let review = try await preview(Data(text.utf8), phone, scope)
        XCTAssertGreaterThan(review.spaceCounts["trainers"].int ?? 0, 0)
        _ = try await restore(review, phone, scope)
        let settled = await phone.account.sync(online: true)
        XCTAssertEqual(settled.refused, 0)
        XCTAssertEqual(settled.pending, 0)
        let programs = try remote.rows(in: "space-coach").filter { $0.kind == "programs" }.map { try RecordValue(json: Data($0.data.utf8)) }
        XCTAssertEqual(programs.map { $0["name"].text }, ["Coach plan"])
    }

    /// Signed out, a backup of a signed-in account restores like any other.
    func testSignedOutPhoneReadsASignedInBackup() async throws {
        let remote = server()
        let (phone, scope) = try await signIn("both@example.invalid", remote)
        let data = try await phone.account.backup(in: scope, online: true, at: now).data
        let store = try WorkoutStore(url: folder().appending(path: "w.sqlite"))
        let first = try await store.previewPhoneRestore(data, in: .local, includeAccount: true, now: now)
        XCTAssertEqual(first.section, 0, "starts on the person's own programs")
        XCTAssertTrue(first.sections.allSatisfy { $0.refusal == nil })
        for section in [0, 1] {
            let review = try await store.previewPhoneRestore(data, in: .local, section: section, includeAccount: true, now: now)
            XCTAssertGreaterThan(review.changes, 0)
            _ = try await store.confirmPhoneRestore(review, write())
            let again = try await store.previewPhoneRestore(data, in: .local, section: section, includeAccount: true, now: now)
            XCTAssertEqual(again.changes, 0)
        }
        let programs = try await store.programFiles(in: .local)
        XCTAssertEqual(Set(programs.map(\.name)), ["Both plan", "Lee plan"])
    }

    func testFilesRefuseOtherVersionsAndSizes() throws {
        let raw = BackupRules.phoneSnapshot([:], at: 1)
        var fields = try XCTUnwrap(raw.fields)
        fields["version"] = 2
        XCTAssertThrowsError(try BackupFile(RecordValue.object(fields).jsonData(), now: 1)) {
            XCTAssertTrue(($0 as? DomainError)?.message.contains("newer version") == true)
        }
        let big = Data(count: BackupRules.maxFileBytes + 1)
        XCTAssertThrowsError(try BackupFile(big, now: 1)) { XCTAssertEqual($0 as? PhoneBackupError, .fileTooLarge) }
        XCTAssertThrowsError(try ProgramFile(big)) { XCTAssertEqual($0 as? PhoneBackupError, .fileTooLarge) }
        XCTAssertThrowsError(try SheetFile(big, fileName: "a.xlsx", at: 1)) { XCTAssertEqual($0 as? PhoneBackupError, .fileTooLarge) }
    }
}
