import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private let month: Int64 = 30 * 86_400_000

private func trainedBlock(_ tx: borrowing StoreCommand) throws {
    _ = try tx.createProgram(name: "Block", weeks: 2, stamp("p"))
    try tx.activate("p", stamp("p", 110))
    try tx.addDay(program: "p", name: "Lift", stamp("day"))
    try tx.addExercise(program: "p", day: "day", input: [
        "name": "Pull up", "metric": "reps_only", "repRange": "8", "defaultSets": 1,
        "restSeconds": 0, "progression": ["unit": "kg", "type": "none", "increment": 0],
    ], stamp("lift"))
    try tx.startWorkout(program: "p", day: "day", week: 1, stamp("session", 200))
    try tx.logSet(plan: "lift:w1:s1", reps: 9, stamp("log", 300))
    try tx.finishWorkout(stamp("work", 400))
    _ = try tx.createProgram(name: "Block", weeks: 2, stamp("q", 500))
    try tx.changeProgram("q", action: .queue, reviewing: tx.programLineup(), stamp("q", 510))
    _ = try tx.createProgram(name: "Run", weeks: 2, type: .cardio, stamp("c", 520))
    try tx.activate("c", stamp("c", 530))
    _ = try tx.createProgram(name: "Draft", weeks: 1, draft: true, stamp("draft", 540))
    try tx.insert(.programs, stamp("template", 550).newRow(["name": "Saved", "isTemplate": true, "weeks": 3]))
}

private func unchangedRows(_ tx: borrowing StoreCommand) throws -> [StoredRecord] {
    try RecordKind.allCases.filter { $0.set == .space }.flatMap { kind in
        try tx.programRowsForLineup(kind).filter { kind != .programs || $0.id != "p" }
            .sorted { $0.id < $1.id }.map { try XCTUnwrap(tx.record(kind, key: $0.id)) }
    }
}

private func recoveryObservation(_ tx: borrowing StoreCommand, deleted: Bool, now: Int64) throws -> RecordValue {
    let lineup = try tx.programLineup()
    let history = try tx.workoutHistory(LocalDates(calendar: .current))
    let shown = history.days.flatMap { $0.1 }.count
    let recent = lineup.recentlyDeleted(at: now).map { $0["id"] }
    XCTAssertEqual(shown, deleted ? 0 : 1)
    XCTAssertEqual(history.exerciseHistories.count, shown)
    XCTAssertEqual(history.workouts.count, shown)
    XCTAssertEqual(recent, deleted ? ["p"] : [])
    XCTAssertTrue(lineup.hasTraining("p"))
    XCTAssertEqual(lineup.schedule.current(.strength)?.id, deleted ? nil : "p")
    XCTAssertEqual(lineup.schedule.current(.cardio)?.id, "c")
    XCTAssertEqual(lineup.schedule.entry("q")?.status, deleted ? .inactive : .next)
    XCTAssertEqual(lineup.templates.map(\.id), ["template"])
    XCTAssertEqual(lineup.drafts.map(\.id), ["draft"])
    let full = try tx.trainingSnapshot().currentPrograms.first { $0.program.id == "p" }
    XCTAssertEqual(full?.progress.currentWeek, deleted ? nil : 2)
    let statuses = lineup.schedule.entries.map { entry -> RecordValue in
        .array([.stringUnits(entry.id), .string(entry.status.rawValue)])
    }
    return [
        "program": try payload(tx, .programs, "p"), "recent": .array(recent), "lineup": .array(statuses),
        "calendar": .integer(Int64(shown)), "histories": .integer(Int64(history.exerciseHistories.count)),
        "week": full.map { .integer(Int64($0.progress.currentWeek)) } ?? .null,
        "logs": .array(full?.progress.logs ?? []),
    ]
}

extension WorkoutStoreTests {
    func testProgramRecoveryWebUndoRestoreCalendarAndQueueAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { try trainedBlock($0) }
        let input = try await store.exportPhoneBackup(in: .local, at: 600)
        let before = try await store.command(in: .local) { try unchangedRows($0) }
        var results = [RecordValue]()
        let initial = try await store.command(in: .local) { tx in
            let review = try tx.programLineup()
            XCTAssertTrue(review.hasTraining("p"))
            XCTAssertFalse(review.hasTraining("q"))
            XCTAssertThrowsError(try tx.recoverProgram(.delete("p", confirmed: false), reviewing: review, stamp())) {
                XCTAssertEqual($0 as? ProgramScheduleError, .needsConfirmation)
            }
            for id: RecordKey in ["draft", "template", SlotID.oneOffs] {
                XCTAssertThrowsError(try tx.recoverProgram(.delete(id, confirmed: true), reviewing: review, stamp()))
            }
            return try recoveryObservation(tx, deleted: false, now: 600)
        }
        results.append(initial)
        func change(_ store: WorkoutStore, _ action: ProgramRecoveryAction, at: Int64) async throws -> ProgramDeletion? {
            let result = try await store.command(in: .local) { tx in
                let snapshot = try tx.recoverProgram(action, reviewing: tx.programLineup(), stamp("save", at))
                XCTAssertEqual(try unchangedRows(tx), before)
                XCTAssertEqual(try tx.record(.programs, id: "p")?.pending, tx.snapshotRevision)
                XCTAssertEqual(try tx.record(.programs, id: "p")?.updatedAt, .integer(at))
                return (snapshot.deletion, try recoveryObservation(tx, deleted: snapshot.deletion != nil, now: at))
            }
            results.append(result.1)
            return result.0
        }
        let receipt = try await change(store, .delete("p", confirmed: true), at: 1000)
        _ = try await change(store, .undo(XCTUnwrap(receipt)), at: 2000)
        _ = try await change(store, .delete("p", confirmed: true), at: 3000)
        let reopened = try WorkoutStore(url: url)
        let old = try XCTUnwrap(receipt)
        try await reopened.command(in: .local) { tx in
            let review = try tx.programLineup()
            XCTAssertThrowsError(try tx.recoverProgram(.undo(old), reviewing: review, stamp("bad", 3001)))
            XCTAssertEqual(review.recentlyDeleted(at: 3000 + month - 1).map(\.id), ["p"])
            XCTAssertTrue(review.recentlyDeleted(at: 3000 + month).isEmpty)
            XCTAssertThrowsError(try tx.recoverProgram(.restore("p"), reviewing: review, stamp("bad", 3000 + month)))
            XCTAssertEqual(try tx.record(.programs, id: "p")?.deletedAt, 3000)
        }
        _ = try await change(reopened, .restore("p"), at: 86_403_000)
        if let dir = ProcessInfo.processInfo.environment["RECOVERY_REPLAY_DIR"] {
            let folder = URL(fileURLWithPath: dir)
            try input.write(to: folder.appendingPathComponent("input.json"))
            try RecordValue.array(results).jsonData().write(to: folder.appendingPathComponent("results.json"))
        }
    }

    func testProgramRecoveryOnlyTrainedCompleteRowsAndOwnedStates() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            for id in ["p", "q", "r", "s"] { try tx.write(.programs, block(id)) }
            // Noncanonical state for p. The state keyed p belongs to q.
            try tx.write(.programStates, ["id": "x", "programId": "p", "status": "active", "updatedAt": 10])
            try tx.write(.programStates, ["id": "p", "programId": "q", "status": "inactive", "updatedAt": 20])
            try tx.write(.workouts, ["id": "w", "programId": "p", "dayId": "gone", "week": 1, "startedAt": 1,
                                     "endedAt": 2, "activeMs": 1, "updatedAt": 2])
            try tx.write(.workouts, ["id": "gone", "programId": "r", "updatedAt": 1, "deletedAt": 1])
            for id in ["q", "r", "s", "gone", "draft", "template", "one-offs"] {
                var fields: RecordValue.Fields = [
                    "programId": .string(id), "setPlanId": "missing", "exerciseId": "gone", "week": 1,
                    "done": .bool(id != "r"), "date": 20, "actualReps": 0,
                ]
                if id == "s" { fields["deletedAt"] = 90 }
                try tx.insert(.setLogs, stamp(id).newRow(fields))
                if !["q", "r", "s"].contains(id) {
                    var p: RecordValue.Fields = ["deletedAt": 60]
                    if id != "gone" {
                        p["weeks"] = 1
                        p["name"] = "Hidden"
                        p["draft"] = .bool(id == "draft")
                        p["isTemplate"] = .bool(id == "template")
                    }
                    try tx.insert(.programs, stamp(id).newRow(p))
                }
            }
        }
        for (index, id) in (["p", "q", "r", "s"] as [RecordKey]).enumerated() {
            try await store.command(in: .local) { tx in
                let review = try tx.programLineup()
                XCTAssertEqual(review.hasTraining(id), index < 2)
                let snapshot = try tx.recoverProgram(.delete(id, confirmed: index < 2), reviewing: review,
                                                     stamp("delete", 300 + Int64(index)))
                XCTAssertNotNil(snapshot.deletion)
            }
        }
        try await store.command(in: .local) { tx in
            let review = try tx.programLineup()
            XCTAssertEqual(review.recentlyDeleted(at: 500).map(\.id), ["q", "p"])
            for id: RecordKey in ["s", "gone", "draft", "template", "one-offs"] {
                XCTAssertThrowsError(try tx.recoverProgram(.restore(id), reviewing: review, stamp()))
            }
            let active = try tx.recoverProgram(.restore("p"), reviewing: review, stamp("p", 600))
            XCTAssertEqual(active.program?.program.id, "p")
            XCTAssertEqual(try payload(tx, .programStates, "p")["programId"], "q")
            XCTAssertEqual(try payload(tx, .programStates, "x")["updatedAt"], 10)
        }
    }
}

extension WorkoutStoreTests {
    func testProgramRecoveryRollbackCancellationStaleActionsAndWorkoutGuard() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url), peer = try WorkoutStore(url: url)
        let old = try await store.command(in: .local) { tx in
            _ = try tx.createProgram(name: "Empty", weeks: 1, stamp("p"))
            return try tx.programLineup()
        }
        try await peer.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.recoverProgram(.delete("p", confirmed: false), reviewing: old, stamp()))
            try tx.insert(.setLogs, stamp("done").newRow(["programId": "p", "exerciseId": "e", "setPlanId": "slot",
                                                        "done": true, "date": 20, "week": 1]))
        }
        let review = try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.recoverProgram(.delete("p", confirmed: false), reviewing: old, stamp())) {
                XCTAssertEqual($0 as? ProgramScheduleError, .stale)
            }
            return try tx.programLineup()
        }
        let before = try await store.command(in: .local) { try $0.record(.programs, id: "p") }
        let cancel = Task {
            try await store.command(in: .local) { tx in
                _ = try tx.recoverProgram(.delete("p", confirmed: true), reviewing: review, stamp("x", 200))
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { try await cancel.value; XCTFail() } catch is CancellationError {}
        let gone = try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.record(.programs, id: "p"), before)
            return try tx.recoverProgram(.delete("p", confirmed: true), reviewing: review, stamp("x", 210))
        }
        let undo = try XCTUnwrap(gone.deletion), removed = try XCTUnwrap(gone.lineup)
        let pending = try await peer.command(in: .local) { try $0.record(.programs, id: "p") }
        do {
            try await store.command(in: .local) { tx in
                _ = try tx.recoverProgram(.undo(undo), reviewing: removed, stamp("x", 250))
                throw CocoaError(.fileWriteOutOfSpace)
            }
            XCTFail()
        } catch CocoaError.fileWriteOutOfSpace {}
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.record(.programs, id: "p"), pending)
            _ = try tx.recoverProgram(.undo(undo), reviewing: removed, stamp("x", 260))
        }
        let deletedAgain = try await store.command(in: .local) { tx in
            try tx.recoverProgram(.delete("p", confirmed: true), reviewing: tx.programLineup(), stamp("x", 270))
        }
        let newer = try XCTUnwrap(deletedAgain.lineup)
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.recoverProgram(.undo(undo), reviewing: newer, stamp()))
            XCTAssertThrowsError(try tx.recoverProgram(.restore("p"), reviewing: removed, stamp()))
            try tx.startOneOff(name: "Busy", stamp("busy", 300))
        }
        try await store.command(in: .local) { tx in
            let busy = try tx.programLineup()
            XCTAssertThrowsError(try tx.recoverProgram(.restore("p"), reviewing: busy, stamp())) {
                XCTAssertEqual($0 as? ProgramScheduleError, .activeWorkout)
            }
            XCTAssertEqual(try tx.session()?.dayId, "busy")
            try tx.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target), stamp("end", 340))
        }
        try await store.command(in: .local) { tx in
            _ = try tx.changeTimer(.start(TimerDraft(.emom), fromEditor: false), reviewing: tx.timerLibrary(), stamp())
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.recoverProgram(.restore("p"), reviewing: tx.programLineup(), stamp()))
            XCTAssertNotNil(try tx.resumedTimers())
        }
    }

    func testProgramRecoveryIsolationAndNewerCurrentWinsOnRestore() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { try trainedBlock($0) }
        let deletion = try await store.command(in: .local) { tx in
            try tx.recoverProgram(.delete("p", confirmed: true), reviewing: tx.programLineup(), stamp("x", 600))
        }
        let receipt = try XCTUnwrap(deletion.deletion), old = try XCTUnwrap(deletion.lineup)
        let away = try await store.switchShownSpace(owner: .account("other"), id: "local")
        try await store.command(in: away) { tx in
            try tx.write(.programs, block("p"))
        }
        try await store.command(in: away) { tx in
            let other = try tx.programLineup()
            XCTAssertTrue(other.recentlyDeleted(at: 700).isEmpty)
            XCTAssertThrowsError(try tx.recoverProgram(.delete("p", confirmed: true), reviewing: other, stamp()))
            XCTAssertThrowsError(try tx.recoverProgram(.undo(receipt), reviewing: other, stamp()))
            XCTAssertEqual(try payload(tx, .programs, "p"), block("p"))
        }
        let homeAgain = try await store.switchShownSpace(owner: .anonymous, id: "local")
        try await store.command(in: homeAgain) { tx in
            XCTAssertThrowsError(try tx.recoverProgram(.restore("p"), reviewing: old, stamp()))
            XCTAssertThrowsError(try tx.recoverProgram(.undo(receipt), reviewing: tx.programLineup(), stamp()))
            try tx.activate("q", stamp("q", 700))
        }
        try await store.command(in: homeAgain) { tx in
            let state = try tx.record(.programStates, id: "q")
            let restored = try tx.recoverProgram(.restore("p"), reviewing: tx.programLineup(), stamp("x", 800))
            XCTAssertEqual(restored.lineup?.schedule.current(.strength)?.id, "q")
            XCTAssertEqual(restored.lineup?.schedule.entry("p")?.status, .inactive)
            XCTAssertEqual(try tx.record(.programStates, id: "q"), state)
            XCTAssertEqual(try tx.workoutHistory(LocalDates(calendar: .current)).workouts.count, 1)
        }
    }

    func testProgramRecoveryClockAheadFractionalReplayAndRealClockLimit() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try trainedBlock(tx)
            var fields = try XCTUnwrap(payload(tx, .programs, "p").fields)
            fields["updatedAt"] = .numeric(601_000.875)
            fields["extra"] = ["original": true]
            try tx.write(.programs, .object(fields))
        }
        let live = try await store.exportPhoneBackup(in: .local, at: 1000)
        try await store.command(in: .local) { tx in
            _ = try tx.recoverProgram(.delete("p", confirmed: true), reviewing: tx.programLineup(), stamp("x", 1000))
            XCTAssertEqual(try tx.record(.programs, id: "p")?.deletedAt, 1000)
            XCTAssertEqual(try tx.record(.programs, id: "p")?.updatedAt, 601_001)
        }
        let deleted = try await store.exportPhoneBackup(in: .local, at: 1000)
        for hidden in [true, false] {
            for _ in 0..<2 {
                let peer = try WorkoutStore(url: url)
                let preview = try await peer.previewPhoneRestore(hidden ? live : deleted, in: .local, includeAccount: false, now: 1100)
                let count = try await peer.confirmPhoneRestore(preview, stamp("file", 1100))
                XCTAssertEqual(count, 0)
                try await peer.command(in: .local) { tx in
                    XCTAssertEqual(try tx.record(.programs, id: "p")?.updatedAt, hidden ? 601_001 : 601_002)
                    XCTAssertEqual(try payload(tx, .programs, "p")["extra"]["original"], true)
                    _ = try recoveryObservation(tx, deleted: hidden, now: 1100)
                }
            }
            if hidden {
                try await store.command(in: .local) { tx in
                    _ = try tx.recoverProgram(.restore("p"), reviewing: tx.programLineup(), stamp("x", 1100))
                }
            }
        }
        let future = try await store.command(in: .local) { tx in
            try tx.revise(.programs, payload(tx, .programs, "p"), stamp("future", 2000 + Int64(BackupRules.maxAhead))) { _ in }
            return try tx.record(.programs, id: "p")
        }
        do {
            try await store.command(in: .local) { tx in
                _ = try tx.recoverProgram(.delete("p", confirmed: true), reviewing: tx.programLineup(), stamp("x", 2000))
            }
            XCTFail()
        } catch PhoneBackupError.rowsWouldBeSkipped(let skipped) { XCTAssertEqual(skipped["future"], 1) }
        let peer = try WorkoutStore(url: url)
        try await peer.command(in: .local) { tx in
            XCTAssertEqual(try tx.record(.programs, id: "p"), future)
            _ = try tx.recoverProgram(.delete("p", confirmed: true), reviewing: tx.programLineup(), stamp("x", 2001))
        }
    }
}

extension WorkoutStoreTests {
    func testProgramRecoveryDeletedBackupIntoEmptyStoreAndFreshReview() async throws {
        let source = try WorkoutStore(url: temporaryStoreURL())
        try await source.command(in: .local) { try trainedBlock($0) }
        try await source.command(in: .local) { tx in
            _ = try tx.recoverProgram(.delete("p", confirmed: true), reviewing: tx.programLineup(), stamp("delete", 600))
        }
        let backup = try await source.exportPhoneBackup(in: .local, at: 700)
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let preview = try await store.previewPhoneRestore(backup, in: .local, includeAccount: false, now: 800)
        _ = try await store.confirmPhoneRestore(preview, stamp("restore", 800))
        let deleted = try await store.command(in: .local) { tx in
            _ = try recoveryObservation(tx, deleted: true, now: 900)
            return try tx.programLineup()
        }
        let peer = try WorkoutStore(url: url)
        try await peer.command(in: .local) { tx in
            try tx.revise(.programs, payload(tx, .programs, "p"), stamp("updated", 910)) { $0["name"] = "Renamed" }
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.recoverProgram(.restore("p"), reviewing: deleted, stamp("stale", 920))) {
                XCTAssertEqual($0 as? ProgramScheduleError, .stale)
            }
            let review = try tx.programLineup()
            XCTAssertEqual(review.recentlyDeleted(at: 920).first?["name"], "Renamed")
            _ = try tx.recoverProgram(.restore("p"), reviewing: review, stamp("fresh", 920))
            XCTAssertEqual(try payload(tx, .programs, "p")["name"], "Renamed")
            _ = try recoveryObservation(tx, deleted: false, now: 920)
        }
    }
}
