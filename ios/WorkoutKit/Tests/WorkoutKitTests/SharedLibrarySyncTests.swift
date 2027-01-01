import Foundation
import os
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync
import XCTest

/// The shared library's saved copy and queue, over the synthetic server.
final class SharedLibrarySyncTests: XCTestCase {
    private let clock = OSAllocatedUnfairLock<Int64>(initialState: 1_800_000_000_000)

    private func folder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private struct Phone {
        let store: WorkoutStore, account: AccountService, scope: ScopeToken
        func entries() async throws -> [LibraryEntry] { try await account.perform(in: scope) { try $0.sharedEntries() } }
        func names() async throws -> [String] { try await entries().map(\.name) }
        func waiting() async throws -> [String] {
            try await account.perform(in: scope) { try $0.waitingSuggestions().map(\.entry.name) }
        }
        func share(_ name: String, metric: String = "weight_reps") async throws {
            let item = try XCTUnwrap(LibrarySuggestion(name: name, metric: metric))
            try await account.perform(in: scope) { try $0.queueSuggestion(item) }
        }
        @discardableResult
        func refresh(online: Bool = true) async -> Bool { await account.refreshLibrary(in: scope, online: online) }
    }

    private func server() -> SyntheticAccountServer {
        SyntheticAccountServer(now: { [clock] in clock.withLock { $0 } })
    }

    private func phone(_ server: SyntheticAccountServer, _ email: String = "a@example.invalid") async throws -> Phone {
        let dir = try folder()
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        let account = AccountService(store: store, environment: .synthetic(server, folder: dir), stamp: { [clock] in
            TrainingWrite(at: clock.withLock { $0 }, ids: SystemIDs())
        })
        _ = await account.start(online: true)
        return try await signIn(store, account, email)
    }

    private func signIn(_ store: WorkoutStore, _ account: AccountService, _ email: String) async throws -> Phone {
        let sent = try await account.sendCode(to: email, captcha: nil)
        _ = try await account.verify(XCTUnwrap(sent.attempt).id, code: SyntheticAccountServer.code, captcha: nil)
        let ready = await account.sync(online: true)
        return Phone(store: store, account: account, scope: try XCTUnwrap(ready.trainingScope))
    }

    private func sends(_ server: SyntheticAccountServer) -> Int { server.events.count { $0 == "library.submit" } }
    private func lists(_ server: SyntheticAccountServer) -> Int { server.events.count { $0 == "library.list" } }

    func testSharedLibraryRefreshesHourlyAndWorksOffline() async throws {
        let remote = server()
        remote.seedLibrary()
        let phone = try await phone(remote)
        let first = await phone.refresh()
        XCTAssertTrue(first)
        var names = try await phone.names()
        XCTAssertEqual(names, ["Synthetic corner twist", "Synthetic sled row"])
        let again = await phone.refresh()
        XCTAssertFalse(again)
        XCTAssertEqual(lists(remote), 1, "at most hourly")
        clock.withLock { $0 += 3_600_000 }
        let same = await phone.refresh()
        XCTAssertFalse(same, "asked again, nothing new")
        XCTAssertEqual(lists(remote), 2)
        remote.setOnline(false)
        clock.withLock { $0 += 3_600_000 }
        _ = await phone.refresh()
        _ = await phone.refresh(online: false)
        names = try await phone.names()
        XCTAssertEqual(names.count, 2, "a failed refresh keeps the saved copy")
    }

    /// A page holds the lineup it showed and refuses to act on an older one.
    /// The library is no part of it, so a refresh can't refuse the next tap.
    func testLibraryChangesNeverMakeAnOpenPageOutOfDate() async throws {
        let remote = server()
        remote.seedLibrary()
        let phone = try await phone(remote), scope = phone.scope
        let lineup = try await phone.account.perform(in: scope) { try $0.programLineup() }
        func stillCurrent(_ message: String, line: UInt = #line) async throws {
            do { try await phone.account.perform(in: scope) { try $0.checkLineup(lineup) } }
            catch { XCTFail("\(message): \(error)", line: line) }
        }
        let changed = await phone.refresh()
        XCTAssertTrue(changed)
        try await stillCurrent("after a refresh")
        try await phone.share("Synthetic one")
        try await stillCurrent("after queueing a suggestion")
        await phone.refresh()
        let waiting = try await phone.waiting()
        XCTAssertEqual(waiting, [])
        try await stillCurrent("after sending it")
        try await phone.account.perform(in: scope) {
            try $0.checkLineup(lineup)
            try $0.startWorkout(program: "program-a", day: "program-a-day", week: 1, TrainingWrite(at: 1, ids: SystemIDs()))
        }

        // Saved together with a record, it still counts.
        let item = try XCTUnwrap(LibrarySuggestion(name: "Synthetic two", metric: "time"))
        let before = try await phone.account.perform(in: scope) { try $0.programLineup() }
        try await phone.account.perform(in: scope) {
            try $0.setActiveSession(nil)
            try $0.queueSuggestion(item)
        }
        do {
            try await phone.account.perform(in: scope) { try $0.checkLineup(before) }
            XCTFail("a changed workout must make the page out of date")
        } catch {}
    }

    func testSuggestionsWaitOfflineThenShowAsPendingUntilApproved() async throws {
        let remote = server()
        let phone = try await phone(remote), other = try await self.phone(remote, "b@example.invalid")
        remote.setOnline(false)
        try await phone.share("Synthetic one")
        try await phone.share("synthetic  ONE", metric: "time")
        try await phone.share("Synthetic two")
        await phone.refresh()
        XCTAssertEqual(sends(remote), 1, "the rest wait after the first gets no answer")
        var waiting = try await phone.waiting()
        XCTAssertEqual(waiting, ["synthetic ONE", "Synthetic two"], "the same name replaces the earlier one")
        var entries = try await phone.entries()
        XCTAssertEqual(entries.map(\.name), ["Synthetic one", "Synthetic two"])
        XCTAssertTrue(entries.allSatisfy(\.pending))

        remote.setOnline(true)
        await phone.refresh()
        waiting = try await phone.waiting()
        XCTAssertEqual(waiting, [])
        entries = try await phone.entries()
        XCTAssertEqual(entries.map(\.name), ["synthetic ONE", "Synthetic two"])
        XCTAssertTrue(entries.allSatisfy { $0.pending && $0.shared?.mine == true })
        await other.refresh()
        var theirs = try await other.names()
        XCTAssertEqual(theirs, [], "nobody else sees it before review")

        remote.approveSuggestion("synthetic one")
        remote.rejectSuggestion("synthetic two")
        clock.withLock { $0 += 3_600_000 }
        await phone.refresh()
        await other.refresh()
        entries = try await phone.entries()
        XCTAssertEqual(entries.map(\.pending), [false])
        theirs = try await other.names()
        XCTAssertEqual(theirs, ["synthetic ONE"])
    }

    func testRefusedSuggestionsAreDroppedAndTheQueueIsBounded() async throws {
        let remote = server(), phone = try await phone(remote)
        for index in 1...55 { try await phone.share("Synthetic lift \(index)") }
        var waiting = try await phone.waiting()
        XCTAssertEqual(waiting.count, 50)
        XCTAssertEqual(waiting.first, "Synthetic lift 6", "the newest fifty stay")
        await phone.refresh()
        waiting = try await phone.waiting()
        XCTAssertEqual(waiting, [])
        XCTAssertEqual(remote.suggestions(from: "a@example.invalid").count, 20, "the server's daily limit")
        let names = try await phone.names()
        XCTAssertEqual(names.count, 20, "a refused one doesn't stay as if it were waiting")
    }

    func testQueuingDuringASendIsNotLost() async throws {
        let remote = server(), phone = try await phone(remote)
        try await phone.share("Synthetic one")
        let hold = remote.hold("library.submit")
        async let running = phone.refresh()
        await hold.arrived.wait()
        // The same name with a new choice, and another one, while the first is on its way.
        try await phone.share("Synthetic one", metric: "time")
        try await phone.share("Synthetic two")
        await phone.refresh()
        hold.release.open()
        _ = await running
        let waiting = try await phone.waiting()
        XCTAssertEqual(waiting, [])
        XCTAssertEqual(remote.suggestions(from: "a@example.invalid"), ["Synthetic one", "Synthetic two"])
    }

    func testSignOutSendsTheQueueThenClearsEverythingForTheNextAccount() async throws {
        let remote = server()
        remote.seedLibrary()
        let phone = try await phone(remote)
        await phone.refresh()
        try await phone.share("Synthetic one")
        _ = try await phone.account.signOut(discardUnsent: false, online: true)
        XCTAssertEqual(remote.suggestions(from: "a@example.invalid"), ["Synthetic one"])
        var rows = try await phone.store.withWriter { try $0.integer("SELECT count(*) FROM shared_library") }
        XCTAssertEqual(rows, 0)

        // Signed out offline: the queue goes and is never sent by the next account.
        let back = try await signIn(phone.store, phone.account, "a@example.invalid")
        try await back.share("Synthetic lost")
        do { _ = try await back.account.signOut(discardUnsent: true, online: false) } catch {}
        _ = await back.account.sync(online: true)
        rows = try await phone.store.withWriter { try $0.integer("SELECT count(*) FROM shared_library") }
        XCTAssertEqual(rows, 0)
        let next = try await signIn(phone.store, phone.account, "b@example.invalid")
        await next.refresh()
        XCTAssertEqual(remote.suggestions(from: "b@example.invalid"), [])
        XCTAssertEqual(remote.suggestions(from: "a@example.invalid"), ["Synthetic one"])
        let names = try await next.names()
        XCTAssertFalse(names.contains { $0.contains("one") || $0.contains("lost") })
        let stale = await back.refresh()
        XCTAssertFalse(stale, "an ended grant does nothing")
    }

    func testAReplyAfterSignOutIsNotKept() async throws {
        let remote = server()
        remote.seedLibrary()
        let phone = try await phone(remote)
        let hold = remote.hold("library.list")
        async let running = phone.refresh()
        await hold.arrived.wait()
        _ = try await phone.account.signOut(discardUnsent: true, online: true)
        hold.release.open()
        let changed = await running
        XCTAssertFalse(changed)
        let rows = try await phone.store.withWriter { try $0.integer("SELECT count(*) FROM shared_library") }
        XCTAssertEqual(rows, 0)
    }

    func testSwitchingSpacesKeepsTheCopyAndTheQueue() async throws {
        let remote = server()
        remote.seedLibrary()
        let phone = try await phone(remote, "both@example.invalid")
        await phone.refresh()
        try await phone.share("Synthetic one")
        let target = ["space-both", "space-pat"].first { $0 != phone.scope.shown.id }!
        let moved = try await phone.account.request(.switchSpace(target), from: phone.scope, online: true)
        let next = Phone(store: phone.store, account: phone.account, scope: try XCTUnwrap(moved.trainingScope))
        XCTAssertEqual(next.scope.shown.id, target)
        let names = try await next.names(), waiting = try await next.waiting()
        XCTAssertEqual(names.count, 3)
        XCTAssertEqual(waiting, ["Synthetic one"])
    }

    func testSignedOutPhoneKeepsNoSuggestionsAndSavedRowsAreCheckedAgain() async throws {
        let store = try WorkoutStore(url: folder().appending(path: "w.sqlite"))
        let item = try XCTUnwrap(LibrarySuggestion(name: "Synthetic one", metric: "time"))
        try await store.command(in: .local) { tx in
            try tx.queueSuggestion(item)
            try tx.storeSharedLibrary([item.local], at: 1)
            XCTAssertEqual(try tx.sharedEntries(), [])
            XCTAssertEqual(try tx.waitingSuggestions(), [])
        }
        let phone = try await phone(server())
        try await phone.share("Synthetic one")
        try await phone.store.withWriter { db in
            try db.execute("""
                UPDATE shared_library SET entries = '[{"id":"1","name":"<script>","metric":"time"},7]', outbox = '{"a":1}'
                """)
        }
        let names = try await phone.names(), waiting = try await phone.waiting()
        XCTAssertEqual(names, [])
        XCTAssertEqual(waiting, [])
    }

    func testMuscleMapCountsSharedExercises() async throws {
        let remote = server(), phone = try await phone(remote)
        let entry = try XCTUnwrap(SharedLibrary.parse([
            "id": "1", "name": "Synthetic sled row", "metric": "weight_reps", "status": "approved",
            "muscles": .array(["lats", "biceps"]), "equipment": .array([]),
        ]))
        let at = clock.withLock { $0 }
        let now = Date(timeIntervalSince1970: Double(at) / 1000)
        func week() async throws -> MuscleHistory.Week {
            let history = try await phone.account.perform(in: phone.scope) {
                try $0.workoutHistory(LocalDates(calendar: Calendar(identifier: .gregorian)))
            }.muscles
            return history[history.start(at: now)]
        }
        try await phone.account.perform(in: phone.scope) { tx in
            var exercise = try XCTUnwrap(try tx.historyRows(.exercises).first?.fields)
            exercise["name"] = "synthetic sled  row"
            try tx.write(.exercises, .object(exercise))
            try tx.write(.setLogs, ["id": "log", "programId": "program-a", "setPlanId": "elsewhere", "exerciseId": "program-a-row",
                                    "week": 1, "done": true, "actualWeight": 20, "actualReps": 8, "date": .integer(at), "updatedAt": .integer(at)])
        }
        let before = try await week()
        XCTAssertEqual(before.unknownNames, ["synthetic sled row"])
        try await phone.account.perform(in: phone.scope) { try $0.storeSharedLibrary([entry], at: at) }
        let after = try await week()
        XCTAssertEqual(after["lats"].sets, 1)
        XCTAssertEqual(after["biceps"].sets, 0.5)
        XCTAssertEqual(after.unknown, 0)
    }
}

private struct SystemIDs: IDSource {
    func nextID() -> String { UUID().uuidString.lowercased() }
}

extension WorkoutStoreTests {
    func testSharedLibraryUpgradeFromThirteenKeepsRowsAndRetries() async throws {
        let url = try temporaryStoreURL()
        let db = try Database(url: url)
        for (index, migrate) in Database.migrations.prefix(13).enumerated() {
            try migrate(db, .local)
            try db.execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
        }
        let tx = StoreCommand(db: db, space: .local, version: 1, loading: nil, receiving: nil)
        try tx.write(.timers, ["id": "keep", "name": "Legacy", "timer": TimerPreset.emom.timer, "updatedAt": 40])
        try db.execute("CREATE TABLE shared_library (collision INTEGER)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 13)
        try db.execute("DROP TABLE shared_library")
        let store = try WorkoutStore(url: url)
        let backup = try Database(url: url.appendingPathExtension("v13.recovery"), readOnly: true)
        XCTAssertEqual(try backup.integer("SELECT count(*) FROM records"), 1)
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.db.integer("SELECT max(version) FROM migrations"), 15)
            XCTAssertEqual(try tx.timerLibrary().saved.first?.name, "Legacy")
            XCTAssertEqual(try tx.sharedEntries(), [])
        }
    }
}
