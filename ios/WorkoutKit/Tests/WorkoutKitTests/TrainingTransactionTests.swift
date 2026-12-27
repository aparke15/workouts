import SQLite3
import WorkoutDomain
import XCTest
@testable import WorkoutStore

extension WorkoutStoreTests {
    func testSessionWriteFailureRollsBackBumpAndUndoThenRetryOnce() async throws {
        struct IDs: IDSource {
            func nextID() -> String { UUID().uuidString }
        }
        let url = try temporaryStoreURL()
        let first = TrainingWrite(at: 100, ids: IDs())
        let attempt = TrainingWrite(at: 200, ids: IDs())
        let undo = TrainingWrite(at: 300, ids: IDs())
        let store = try WorkoutStore(url: url)
        let exercise = try await store.command(in: .local) { tx in
            let program = try tx.createProgram(name: "Test", weeks: 2, first)
            try tx.activate(program, first)
            let day = try tx.addDay(program: program, name: "Day", first)
            let exercise = try tx.addExercise(program: program, day: day, input: [
                "name": "Row", "metric": "weight_reps", "defaultSets": 1, "repRange": "8-12",
                "startWeight": 20, "restSeconds": 60,
                "progression": ["type": "double_progression", "unit": "kg", "increment": 2],
            ], first)
            try tx.startWorkout(program: program, day: day, week: 1, first)
            return exercise
        }
        let plan = SlotID.plan(exercise, week: 1, set: 1)
        let future = try SlotID.plan(exercise, week: 2, set: 1).requireString()
        try await store.withWriter { db in
            // Fail at the final session write, after saving the log, plans and undo.
            try db.execute("""
                CREATE TEMP TRIGGER fail_save BEFORE INSERT ON active_session
                BEGIN SELECT RAISE(ABORT, 'session write failed'); END
                """)
        }
        do {
            try await store.command(in: .local) { try $0.logSet(plan: plan, weight: 20, reps: 12, attempt) }
            XCTFail("Expected SQLite to abort the write")
        } catch StoreError.sqlite(let code, _, _) {
            XCTAssertEqual(code, SQLITE_CONSTRAINT)
        }
        try await store.command(in: .local) { tx in
            XCTAssertNil(try tx.session()?.undoSequence)
            XCTAssertEqual(try tx.record(.setPlans, id: future)?.pending, 1)
            XCTAssertEqual(try tx.db.integer("SELECT version FROM shown_space"), 1)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind = 'setLogs'"), 0)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 0)
        }
        try await store.withWriter { try $0.execute("DROP TRIGGER fail_save") }
        try await store.command(in: .local) { try $0.logSet(plan: plan, weight: 20, reps: 12, attempt) }
        do {
            try await store.command(in: .local) { try $0.logSet(plan: plan, weight: 20, reps: 12, attempt) }
            XCTFail("Stale tap must not add a second log")
        } catch StoreError.invalidRecord {}
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let row = try XCTUnwrap(tx.record(.setPlans, id: future))
            XCTAssertEqual(row.pending, 2)
            XCTAssertEqual(try RecordValue(json: Data(row.payload.utf8))["goalWeight"], 22)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind = 'setLogs' AND pending = 2"), 1)
            let sequence = try XCTUnwrap(tx.session()?.undoSequence)
            XCTAssertEqual(sequence, 2)
            try tx.undoLastSet(sequence: sequence, undo)
        }
        try await reopened.command(in: .local) { tx in
            let row = try XCTUnwrap(tx.record(.setPlans, id: future))
            XCTAssertEqual(row.pending, 3)
            XCTAssertEqual(try RecordValue(json: Data(row.payload.utf8))["goalWeight"], 20)
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, plan)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 0)
        }
    }
}
