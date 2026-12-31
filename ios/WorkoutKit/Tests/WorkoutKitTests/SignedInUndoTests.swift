import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

/// Undo for Swap for today and Discard workout while signed in (#120).
/// Real SQLite and the synthetic record server. A second device signed in to
/// the same space shows what reached the server.
final class SignedInUndoTests: XCTestCase {
    private struct IDs: IDSource {
        let counter = OSAllocatedUnfairLock(initialState: 0)
        func nextID() -> String { counter.withLock { $0 += 1; return "undo-\($0)" } }
    }
    private struct Phone {
        let account: AccountService, scope: ScopeToken, store: WorkoutStore
        func perform<T: Sendable>(_ body: @Sendable (borrowing StoreCommand) throws -> T) async throws -> T {
            try await account.perform(in: scope, body)
        }
    }
    /// A row without its version. Undo restores content as a newer edit.
    private typealias Rows = [CorrectionRowKey: RecordValue]

    private let clock = OSAllocatedUnfairLock(initialState: Int64(1_000))
    private let ids = IDs()

    private func write() -> TrainingWrite { TrainingWrite(at: clock.withLock { $0 += 10; return $0 }, ids: ids) }

    private func server() -> SyntheticAccountServer { SyntheticAccountServer(now: { [clock] in clock.withLock { $0 } }) }

    private func open(_ email: String, _ space: String, _ remote: SyntheticAccountServer) async throws -> Phone {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        let account = AccountService(store: store, environment: .synthetic(remote, folder: dir), stamp: { [clock, ids] in
            TrainingWrite(at: clock.withLock { $0 }, ids: ids)
        })
        _ = await account.start(online: true)
        let sent = try await account.sendCode(to: email, captcha: nil)
        _ = try await account.verify(XCTUnwrap(sent.attempt).id, code: SyntheticAccountServer.code, captcha: nil)
        var ready = await account.sync(online: true)
        if ready.trainingScope?.shown.id != space {
            ready = try await account.request(.switchSpace(space), from: XCTUnwrap(ready.trainingScope), online: true)
        }
        let scope = try XCTUnwrap(ready.trainingScope)
        XCTAssertEqual(scope.shown.id, space)
        return Phone(account: account, scope: scope, store: store)
    }

    private func sync(_ phone: Phone, line: UInt = #line) async {
        let after = await phone.account.sync(online: true)
        XCTAssertEqual(after.activity, .idle, line: line)
        XCTAssertEqual(after.pending, 0, line: line)
        XCTAssertEqual(after.refused, 0, line: line)
    }

    private func live(_ phone: Phone, _ program: RecordKey) async throws -> Rows {
        try await phone.perform { tx in
            try tx.programImage(program).filter { !$0.value.has("deletedAt") }.mapValues { row in
                var fields = row.fields ?? [:]
                fields["updatedAt"] = nil
                return .object(fields)
            }
        }
    }

    /// Program plans exist, then a workout starts and one set is logged.
    private func train(_ phone: Phone, _ program: RecordKey, _ prepare: @Sendable (borrowing StoreCommand) throws -> Void = { _ in }) async throws {
        let day = RecordKey((program.string ?? "") + "-day"), exercise = RecordKey((program.string ?? "") + "-row")
        let cycle = write(), start = write(), log = write()
        try await phone.perform { try $0.addProgramCycle(program, reviewing: $0.programLineup(), cycle) }
        try await phone.perform { tx in
            try prepare(tx)
            try tx.startWorkout(program: program, day: day, week: 1, start)
            try tx.logSet(plan: SlotID.plan(exercise, week: 1, set: 1), weight: 20, reps: 10, log)
        }
    }

    private func swap(_ phone: Phone, _ exercise: RecordKey, _ name: String = "Pulldown") async throws -> CorrectionReceipt {
        let stamp = write()
        return try await phone.perform { tx in
            let target = try XCTUnwrap(tx.trainingSnapshot().target)
            let receipt = try XCTUnwrap(tx.correct(.swapToday(target, exercise: exercise, name: name, startWeight: 30), stamp))
            XCTAssertEqual(receipt.kind, .swappedToday)
            return receipt
        }
    }

    private func discard(_ phone: Phone) async throws -> CorrectionReceipt {
        let stamp = write()
        return try await phone.perform { tx in
            let receipt = try XCTUnwrap(tx.correct(.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target)), stamp))
            XCTAssertEqual(receipt.kind, .workoutDiscarded)
            XCTAssertNil(try tx.session())
            return receipt
        }
    }

    private func undo(_ phone: Phone, _ receipt: CorrectionReceipt) async throws {
        let stamp = write()
        try await phone.perform { _ = try $0.correct(.undo(receipt), stamp) }
    }

    private func count(_ phone: Phone, _ table: StaticString) async throws -> Int64 {
        try await phone.store.withWriter { try $0.integer(table) }
    }

    private let slots: StaticString = "SELECT count(*) FROM workout_swap_slots"

    // MARK: swap for today

    func testUndoSwapBeforeAndAfterItWasSentReachesASecondDevice() async throws {
        for sent in [false, true] {
            let remote = server(), id: RecordKey = "program-a"
            let phone = try await open("a@example.invalid", "space-a", remote)
            let peer = try await open("a@example.invalid", "space-a", remote)
            try await train(phone, id)
            await sync(phone)
            let before = try await live(phone, id)
            let receipt = try await swap(phone, "program-a-row")
            if sent {
                await sync(phone)
                await sync(peer)
                let seen = try await live(peer, id)
                XCTAssertTrue(seen.values.contains { $0["name"] == "Pulldown" })
                XCTAssertNil(seen[CorrectionRowKey(kind: .setPlans, id: "program-a-row:w1:s2")])
            }
            try await undo(phone, receipt)
            let after = try await live(phone, id)
            XCTAssertEqual(after, before, "sent: \(sent)")
            let left = try await count(phone, slots)
            XCTAssertEqual(left, 0)
            await sync(phone)
            await sync(peer)
            let arrived = try await live(peer, id)
            XCTAssertEqual(arrived, before, "sent: \(sent)")
            // The restored set can be logged and reaches the other device.
            let stamp = write()
            try await phone.perform { try $0.logSet(plan: "program-a-row:w1:s2", weight: 20, reps: 9, stamp) }
            await sync(phone)
            await sync(peer)
            let logs = try await peer.perform { try $0.liveRows(.setLogs, program: id).count }
            XCTAssertEqual(logs, 2)
        }
    }

    func testUndoSwapRestoresTheChosenGoalWithItsOriginalTime() async throws {
        let remote = server(), id: RecordKey = "program-a", slot: RecordKey = "program-a-row:w1:s2"
        let phone = try await open("a@example.invalid", "space-a", remote)
        let goal = write()
        try await train(phone, id) { tx in
            let row = try XCTUnwrap(tx.record(.setPlans, key: slot))
            var fields = try XCTUnwrap(RecordValue(json: Data(row.payload.utf8)).fields)
            fields["override"] = ["weight": 42, "propagate": false]
            fields["overrideAt"] = .integer(goal.at)
            fields["updatedAt"] = .integer(goal.at)
            try tx.write(.setPlans, .object(fields))
        }
        let receipt = try await swap(phone, "program-a-row")
        await sync(phone)
        try await undo(phone, receipt)
        await sync(phone)
        let data = try XCTUnwrap(remote.rows(in: "space-a").first { $0.kind == "setPlans" && $0.id == slot.string }).data
        let stored = try RecordValue(json: Data(data.utf8))
        XCTAssertFalse(stored.has("deletedAt"))
        XCTAssertEqual(stored["override"], ["weight": 42, "propagate": false])
        XCTAssertEqual(stored["overrideAt"], .integer(goal.at))
        XCTAssertGreaterThan(stored["updatedAt"].number ?? 0, Double(goal.at))
    }

    /// Only the reached half of a superset pair is swapped and given back.
    func testUndoSwapInASupersetKeepsThePartner() async throws {
        let remote = server(), id: RecordKey = "program-a"
        let phone = try await open("a@example.invalid", "space-a", remote)
        let peer = try await open("a@example.invalid", "space-a", remote)
        let add = write(), link = write()
        try await phone.perform { tx in
            let press = try tx.addExercise(program: id, day: "program-a-day", input: [
                "name": "Press", "metric": "weight_reps", "defaultSets": 2, "repRange": "8-12", "startWeight": 40,
                "restSeconds": 0, "progression": ["type": "double_progression", "unit": "kg", "increment": 2],
            ], add)
            try tx.linkToNext(program: id, day: "program-a-day", week: 1, exercise: "program-a-row", next: press, link: true, link)
        }
        try await train(phone, id)
        let before = try await live(phone, id)
        let group = before[CorrectionRowKey(kind: .exercises, id: "program-a-row")]?["supersetId"]
        XCTAssertNotNil(group?.text)
        let next = try await phone.perform { try $0.trainingSnapshot().workout?.next?.id }
        let first = try await swap(phone, "program-a-row")
        let replaced = try await live(phone, id)
        XCTAssertEqual(replaced.values.first { $0["name"] == "Pulldown" }?["supersetId"], group)
        await sync(phone)
        try await undo(phone, first)
        let restored = try await live(phone, id)
        XCTAssertEqual(restored, before)
        let order = try await phone.perform { try $0.trainingSnapshot().workout?.next?.id }
        XCTAssertEqual(order, next)
        let second = try await swap(phone, "program-a-row", "Curl")
        let whole = try await discard(phone)
        await sync(phone)
        try await undo(phone, whole)
        try await undoRefused(phone, second)
        await sync(phone)
        await sync(peer)
        let mine = try await live(phone, id), theirs = try await live(peer, id)
        XCTAssertEqual(theirs, mine)
        XCTAssertEqual(mine.values.filter { $0["supersetId"] == group && $0.has("supersetId") }.count, 3)
    }

    private func undoRefused(_ phone: Phone, _ receipt: CorrectionReceipt, line: UInt = #line) async throws {
        let program = receipt.program
        let before = try await phone.perform { try $0.programImage(program) }
        do {
            try await undo(phone, receipt)
            XCTFail("Undo was allowed", line: line)
        } catch { XCTAssertEqual(error as? CorrectionError, .changed, line: line) }
        let after = try await phone.perform { try $0.programImage(program) }
        XCTAssertEqual(after, before, line: line)
    }

    // MARK: discard

    func testUndoDiscardWithASwapInItAndThenGiveBack() async throws {
        for sent in [false, true] {
            let remote = server(), id: RecordKey = "program-a"
            let phone = try await open("a@example.invalid", "space-a", remote)
            let peer = try await open("a@example.invalid", "space-a", remote)
            try await train(phone, id)
            let planned = try await live(phone, id)
            _ = try await swap(phone, "program-a-row")
            if sent { await sync(phone) }
            let before = try await live(phone, id)
            let links = try await count(phone, slots)
            XCTAssertEqual(links, 1)
            let session = try await phone.perform { try $0.session()?.startedAt }
            let receipt = try await discard(phone)
            let dropped = try await count(phone, slots)
            XCTAssertEqual(dropped, 0)
            if sent {
                await sync(phone)
                await sync(peer)
                let seen = try await live(peer, id)
                XCTAssertFalse(seen.keys.contains { $0.kind == .setLogs })
                XCTAssertFalse(seen.values.contains { $0["name"] == "Pulldown" })
            }
            try await undo(phone, receipt)
            let after = try await live(phone, id)
            XCTAssertEqual(after, before, "sent: \(sent)")
            let reopened = try await phone.perform { try $0.session()?.startedAt }
            XCTAssertEqual(reopened, session)
            await sync(phone)
            await sync(peer)
            let arrived = try await live(peer, id)
            XCTAssertEqual(arrived, before, "sent: \(sent)")
            // Giving the set back later still finds its original slot.
            let back = write()
            try await phone.perform { tx in
                let view = try tx.trainingSnapshot()
                let swap = try XCTUnwrap(view.workout?.exercises.first { $0.has("swapOf") })
                try tx.unswap(XCTUnwrap(view.target), replacement: swap.id, back)
            }
            // The deleted replacement keeps its own plan row, as after any give back.
            func visible(_ rows: Rows) -> Set<CorrectionRowKey> {
                Set(rows.filter { key, row in
                    key.kind != .setPlans || rows[CorrectionRowKey(kind: .exercises, id: row["exerciseId"].key ?? "")] != nil
                }.keys)
            }
            let given = try await live(phone, id)
            XCTAssertEqual(visible(given), visible(planned), "sent: \(sent)")
            await sync(phone)
            await sync(peer)
            let final = try await live(peer, id)
            XCTAssertEqual(visible(final), visible(planned), "sent: \(sent)")
        }
    }

    func testUndoDiscardRestoresTheNoteAndAnEmptyWorkout() async throws {
        let remote = server(), id: RecordKey = "program-a"
        let phone = try await open("a@example.invalid", "space-a", remote)
        try await train(phone, id)
        let note = write()
        try await phone.perform { try $0.setWorkoutNote(XCTUnwrap($0.trainingSnapshot().target), exercise: "program-a-row", text: "Smooth", note) }
        let before = try await live(phone, id)
        let receipt = try await discard(phone)
        await sync(phone)
        try await undo(phone, receipt)
        let after = try await live(phone, id)
        XCTAssertEqual(after, before)
        XCTAssertTrue(after.keys.contains { $0.kind == .exerciseNotes })
        await sync(phone)
    }

    // MARK: something changed in between

    func testUndoAfterAPullChangedTheProgramWritesNothing() async throws {
        for whole in [false, true] {
            let remote = server(), id: RecordKey = "program-a"
            let phone = try await open("a@example.invalid", "space-a", remote)
            try await train(phone, id)
            await sync(phone)
            let peer = try await open("a@example.invalid", "space-a", remote)
            let receipt: CorrectionReceipt = whole ? try await discard(phone) : try await swap(phone, "program-a-row")
            await sync(phone)
            await sync(peer)
            // The other device changes the exercise the swap also wrote.
            let edit = write()
            try await peer.perform { tx in
                let row = try XCTUnwrap(tx.trainingProgram(id).progress.exercises.first { $0.id == "program-a-row" })
                try tx.revise(.exercises, row, edit) { $0["restSeconds"] = 90 }
            }
            await sync(peer)
            await sync(phone)
            try await undoRefused(phone, receipt)
            let running = try await phone.perform { try $0.session() != nil }
            XCTAssertEqual(running, !whole)
            let pending = await phone.account.syncIfPending(online: true).pending
            XCTAssertEqual(pending, 0)
        }
    }

    // MARK: roles

    func testClientUndoesASwapAndADiscardInATrainersSpace() async throws {
        let remote = server(), id: RecordKey = "program-coach"
        let phone = try await open("client@example.invalid", "space-coach", remote)
        let trainer = try await open("coach@example.invalid", "space-coach", remote)
        try await train(phone, id)
        await sync(phone)
        let before = try await live(phone, id)
        let swapped = try await swap(phone, "program-coach-row")
        await sync(phone)
        try await undo(phone, swapped)
        await sync(phone)
        await sync(trainer)
        var seen = try await live(trainer, id)
        XCTAssertEqual(seen, before)
        let discarded = try await discard(phone)
        await sync(phone)
        try await undo(phone, discarded)
        await sync(phone)
        await sync(trainer)
        seen = try await live(trainer, id)
        XCTAssertEqual(seen, before)
    }

    func testTrainerNeverWritesOrDiscardsTheClientsNotes() async throws {
        let remote = server(), id: RecordKey = "program-coach"
        let trainer = try await open("coach@example.invalid", "space-coach", remote)
        let client = try await open("client@example.invalid", "space-coach", remote)
        try await train(trainer, id)
        let own = write()
        do {
            try await trainer.perform { try $0.setWorkoutNote(XCTUnwrap($0.trainingSnapshot().target), exercise: "program-coach-row", text: "Mine", own) }
            XCTFail("A trainer wrote the client's note")
        } catch { XCTAssertEqual(error as? ProgramPermissionError, .clientWritesNotes) }
        await sync(trainer)
        await sync(client)
        let start = write(), note = write()
        try await client.perform { tx in
            try tx.startWorkout(program: id, day: "program-coach-day", week: 1, start)
            try tx.setWorkoutNote(XCTUnwrap(tx.trainingSnapshot().target), exercise: "program-coach-row", text: "Knee hurt", note)
        }
        await sync(client)
        await sync(trainer)
        let receipt = try await discard(trainer)
        let kept = try await trainer.perform { try $0.liveRows(.exerciseNotes, program: id).map { $0["text"].text } }
        XCTAssertEqual(kept, ["Knee hurt"])
        await sync(trainer)
        try await undo(trainer, receipt)
        await sync(trainer)
        // The client's own space still takes notes.
        let home = try await open("coach@example.invalid", "space-own", remote)
        try await train(home, "program-own")
        let mine = write()
        try await home.perform { try $0.setWorkoutNote(XCTUnwrap($0.trainingSnapshot().target), exercise: "program-own-row", text: "Mine", mine) }
        await sync(home)
    }

    // MARK: while a sync is still settling

    /// A swap then only hides the original set. Whether or not that sync
    /// finishes before Undo, the set must not come back beside its replacement.
    func testUndoWhileASyncSettlesNeverDuplicatesSets() async throws {
        for settled in [false, true] {
            let remote = server(), id: RecordKey = "program-a"
            let phone = try await open("a@example.invalid", "space-a", remote)
            try await train(phone, id)
            await sync(phone)
            let planned = try await live(phone, id)
            try await phone.perform { try $0.scheduleRegeneration(id) }
            let first = try await swap(phone, "program-a-row")
            try await undo(phone, first)
            let returned = try await live(phone, id)
            XCTAssertEqual(returned, planned)

            _ = try await swap(phone, "program-a-row")
            func sets() async throws -> [String?] {
                try await phone.perform { tx in
                    let day = try XCTUnwrap(tx.trainingSnapshot().workout)
                    return day.plans.map { plan in day.exercises.first { $0["id"] == plan["exerciseId"] }?["name"].text }
                }
            }
            let before = try await sets()
            XCTAssertEqual(before, ["Row", "Pulldown"])
            let receipt = try await discard(phone)
            if settled { await sync(phone) }
            try await undo(phone, receipt)
            let after = try await sets()
            XCTAssertEqual(after, before, "settled: \(settled)")
            await sync(phone)
            let final = try await sets()
            XCTAssertEqual(final, before, "settled: \(settled)")
            let peer = try await open("a@example.invalid", "space-a", remote)
            let mine = try await live(phone, id), theirs = try await live(peer, id)
            XCTAssertEqual(theirs, mine)
        }
    }
}
