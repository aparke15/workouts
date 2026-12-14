import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

final class SupersetSwapTests: XCTestCase {
    private struct Pair: Sendable {
        let file: URL
        let write: TrainingWrite
        let program, day, a, b: RecordKey

        func open() throws -> WorkoutStore { try WorkoutStore(url: file) }

        func set(_ exercise: RecordKey, _ number: Int) -> RecordKey {
            SlotID.plan(exercise, week: 1, set: number)
        }

        func snapshot() async throws -> TrainingSnapshot {
            try await open().command(in: .local) { try $0.trainingSnapshot() }
        }

        func swap(_ exercise: RecordKey, to name: String = "X") async throws -> RecordKey {
            try await open().command(in: .local) { tx in
                try tx.quickSwap(XCTUnwrap(tx.trainingSnapshot().target), exercise: exercise,
                                 name: name, startWeight: 15, write)
            }
        }

        // Each tap opens a fresh writer, including when the clock is unchanged.
        func log(_ exercise: RecordKey, _ number: Int, skip: Bool = false, rest: String? = nil,
                 seconds: Int64 = 90, file: StaticString = #filePath, line: UInt = #line) async throws {
            let plan = set(exercise, number)
            try await open().command(in: .local) { tx in
                let before = try tx.trainingSnapshot()
                XCTAssertEqual(before.workout?.next?.id, plan, file: file, line: line)
                let target = try XCTUnwrap(before.target)
                if skip { try tx.skipSet(target: target, plan: plan, write) }
                else { try tx.logSet(target: target, plan: plan, weight: 15, reps: 12, write) }
                let after = try tx.trainingSnapshot()
                XCTAssertEqual(after.workout?.logs[plan]?["done"], .bool(!skip), file: file, line: line)
                XCTAssertEqual(after.session?.rest?.label, rest, file: file, line: line)
                XCTAssertEqual(after.session?.rest?.deadline, rest.map { _ in write.at + seconds * 1000 },
                               file: file, line: line)
            }
        }
    }

    private func makePair(_ aCount: Int = 3, _ bCount: Int = 3, oneOff: Bool = false) async throws -> Pair {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "swap.sqlite")
        let write = TrainingWrite(at: 1000, ids: Counter(offset: 0))
        @Sendable func input(_ name: String, _ count: Int, _ rest: Int) -> JSON {
            ["name": .string(name), "metric": "weight_reps", "defaultSets": .count(count),
             "restSeconds": .count(rest), "repRange": "8-12", "startWeight": 15,
             "progression": ["type": "none", "unit": "kg", "increment": 0]]
        }
        return try await WorkoutStore(url: file).command(in: .local) { tx in
            let program, day, a, b: RecordKey
            if oneOff {
                program = SlotID.oneOffs
                day = try tx.startOneOff(name: "Hotel", write)
                a = try tx.addWorkoutExercise(XCTUnwrap(tx.trainingSnapshot().target), input: input("A", aCount, 45), write)
                b = try tx.addWorkoutExercise(XCTUnwrap(tx.trainingSnapshot().target), input: input("B", bCount, 90), write)
            } else {
                program = try tx.createProgram(name: "Training", weeks: 2, write)
                try tx.activate(program, write)
                day = try tx.addDay(program: program, name: "Upper", write)
                a = try tx.addExercise(program: program, day: day, input: input("A", aCount, 45), write)
                b = try tx.addExercise(program: program, day: day, input: input("B", bCount, 90), write)
                try tx.linkToNext(program: program, day: day, week: 1, exercise: a, next: b, link: true, write)
                try tx.startWorkout(program: program, day: day, week: 1, write)
            }
            return Pair(file: file, write: write, program: program, day: day, a: a, b: b)
        }
    }

    func testFirstMemberKeepsRoundPositionThroughUndoAndRelaunch() async throws {
        let p = try await makePair()
        try await p.log(p.a, 1)
        try await p.log(p.b, 1, rest: "A + B")
        let before = try await p.snapshot()
        let x = try await p.swap(p.a)
        let swapped = try await p.snapshot()
        XCTAssertEqual(swapped.workout?.plans.map(\.id), [
            p.set(p.a, 1), p.set(p.b, 1), p.set(x, 1), p.set(p.b, 2), p.set(x, 2), p.set(p.b, 3),
        ])
        XCTAssertEqual(swapped.workout?.logs, before.workout?.logs)
        XCTAssertEqual(swapped.session?.rest, before.session?.rest)
        try await p.log(x, 1)
        try await p.open().command(in: .local) { tx in
            let current = try tx.trainingSnapshot()
            XCTAssertEqual(current.workout?.next?.id, p.set(p.b, 2))
            XCTAssertThrowsError(try tx.skipSet(plan: p.set(x, 2), p.write))
            try tx.undoLastSet(sequence: XCTUnwrap(current.session?.undoSequence), p.write)
        }
        try await p.log(x, 1)
        try await p.log(p.b, 2, skip: true, rest: "A + X + B")
        try await p.log(x, 2)
        try await p.log(p.b, 3)
        let finished = try await p.snapshot()
        XCTAssertNil(finished.workout?.next)
        XCTAssertEqual(finished.workout?.logs.count, 6)
    }

    func testSecondMemberThenUnevenChainWithSkip() async throws {
        let p = try await makePair()
        try await p.log(p.a, 1)
        try await p.log(p.b, 1, rest: "A + B")
        try await p.log(p.a, 2)
        let x = try await p.swap(p.b)
        try await p.log(x, 1, rest: "A + B + X")
        try await p.log(p.a, 3)
        try await p.log(x, 2)

        let q = try await makePair(4, 3)
        try await q.log(q.a, 1)
        try await q.log(q.b, 1, rest: "A + B")
        let first = try await q.swap(q.a)
        try await q.log(first, 1)
        try await q.log(q.b, 2, rest: "A + X + B")
        let y = try await q.swap(first, to: "Y")
        let chain = try await q.snapshot()
        XCTAssertEqual(chain.workout?.plans.map(\.id), [
            q.set(q.a, 1), q.set(q.b, 1), q.set(first, 1), q.set(q.b, 2),
            q.set(y, 1), q.set(q.b, 3), q.set(y, 2),
        ])
        try await q.log(y, 1, skip: true)
        try await q.log(q.b, 3, rest: "A + X + Y + B")
        try await q.log(y, 2)
    }

    func testSelectedSetFollowsAfterSetRatherThanFirstOpenPlan() async throws {
        let p = try await makePair()
        try await p.open().command(in: .local) { tx in
            try tx.logSelectedSet(XCTUnwrap(tx.trainingSnapshot().target), plan: p.set(p.a, 2),
                                  weight: 15, reps: 12, p.write)
        }
        // A1 remains open. The web logger sends A2 to B's first open set.
        try await p.log(p.b, 1, rest: "A + B")
        try await p.open().command(in: .local) { tx in
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, p.set(p.a, 1))
            try tx.undoLastSet(sequence: XCTUnwrap(tx.session()?.undoSequence), p.write)
        }
        try await p.log(p.b, 1, rest: "A + B")
    }

    func testSelectedSetStaysOnUnlinkedExerciseAcrossReopenAndUndo() async throws {
        let p = try await makePair(1, 2, oneOff: true)
        try await p.open().command(in: .local) { tx in
            try tx.logSelectedSet(XCTUnwrap(tx.trainingSnapshot().target), plan: p.set(p.b, 2),
                                  weight: 15, reps: 12, p.write)
        }
        // B2 was selected out of order. Stay on B1 until B is exhausted.
        try await p.log(p.b, 1, rest: "B")
        try await p.open().command(in: .local) { tx in
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, p.set(p.a, 1))
            try tx.undoLastSet(sequence: XCTUnwrap(tx.session()?.undoSequence), p.write)
        }
        let reopened = try await p.snapshot()
        XCTAssertEqual(reopened.workout?.next?.id, p.set(p.b, 1))
        XCTAssertNotNil(reopened.workout?.logs[p.set(p.b, 2)])
        XCTAssertNil(reopened.workout?.logs[p.set(p.a, 1)])
    }

    private enum Failure: Error { case afterLink }

    func testOneOffVisiblePairRollbackUnlinkAndCopy() async throws {
        let p = try await makePair(1, 2, oneOff: true)
        try await p.log(p.a, 1, rest: "A", seconds: 45)
        let c = try await p.swap(p.b, to: "C")
        let before = try await p.snapshot()
        XCTAssertEqual(before.workout?.exercises.map(\.id), [p.a, c])
        let target = try XCTUnwrap(before.target)
        let hidden = try await p.open().command(in: .local) { tx in
            XCTAssertThrowsError(try tx.linkOneOff(target, exercise: p.a, next: p.b, link: true, p.write))
            XCTAssertThrowsError(try tx.linkOneOff(target, exercise: c, next: p.a, link: true, p.write))
            return try XCTUnwrap(tx.record(.exercises, id: p.b.requireString()))
        }
        do {
            try await p.open().command(in: .local) { tx in
                try tx.linkOneOff(target, exercise: p.a, next: c, link: true, p.write)
                throw Failure.afterLink
            }
            XCTFail("Expected rollback")
        } catch Failure.afterLink {}
        let rolledBack = try await p.snapshot()
        XCTAssertEqual(rolledBack.session, before.session)
        XCTAssertEqual(rolledBack.workout?.exercises, before.workout?.exercises)
        for link in [true, false, true] {
            try await p.open().command(in: .local) { tx in
                let fresh = try XCTUnwrap(tx.trainingSnapshot().target)
                if fresh != target {
                    XCTAssertThrowsError(try tx.linkOneOff(target, exercise: p.a, next: c, link: link, p.write))
                }
                try tx.linkOneOff(fresh, exercise: p.a, next: c, link: link, p.write)
                let day = try XCTUnwrap(tx.trainingSnapshot().workout)
                XCTAssertEqual(day.labels, link ? [p.a: "A1", c: "A2"] : [:])
                XCTAssertEqual(try tx.record(.exercises, id: p.b.requireString()), hidden)
                for id in [p.a, c] {
                    XCTAssertEqual(try tx.record(.exercises, id: id.requireString())?.pending, tx.version)
                }
            }
        }
        let linked = try await p.snapshot()
        try await p.log(c, 1, rest: "A + C")
        try await p.log(c, 2)
        try await p.open().command(in: .local) { tx in
            try tx.finishWorkout(p.write)
            try tx.startOneOff(name: "Copy", from: p.day, p.write)
        }
        let copy = try await p.snapshot()
        let day = try XCTUnwrap(copy.workout)
        XCTAssertEqual(day.exercises.map { $0["name"] }, ["A", "C"])
        XCTAssertEqual(day.labels.values.sorted(), ["A1", "A2"])
        XCTAssertNotEqual(day.exercises.first?["supersetId"], linked.workout?.exercises.first?["supersetId"])
        XCTAssertEqual(day.plans.count, 3)
    }

    func testLaterWeekIgnoresInactiveReplacementAndRejectsWrongPair() async throws {
        let p = try await makePair()
        try await p.log(p.a, 1)
        try await p.log(p.b, 1, rest: "A + B")
        let x = try await p.swap(p.a)
        try await p.open().command(in: .local) { tx in
            try tx.finishWorkout(p.write, target: XCTUnwrap(tx.trainingSnapshot().target), skippingOpen: true)
        }
        let old = try await p.open().command(in: .local) { tx in
            XCTAssertThrowsError(try tx.linkToNext(program: p.program, day: p.day, week: 1,
                                                  exercise: p.a, next: x, link: false, p.write))
            XCTAssertThrowsError(try tx.linkToNext(program: p.program, day: p.day, week: 2,
                                                  exercise: p.a, next: x, link: false, p.write))
            return try XCTUnwrap(tx.record(.exercises, id: x.requireString()))
        }
        for link in [false, true] {
            try await p.open().command(in: .local) { tx in
                try tx.linkToNext(program: p.program, day: p.day, week: 2,
                                  exercise: p.a, next: p.b, link: link, p.write)
                let current = try tx.trainingProgram(p.program).day(p.day, week: 2)
                XCTAssertEqual(current.exercises.map(\.id), [p.a, p.b])
                XCTAssertEqual(current.labels, link ? [p.a: "A1", p.b: "A2"] : [:])
                XCTAssertEqual(try tx.record(.exercises, id: x.requireString()), old)
            }
        }
    }
}
