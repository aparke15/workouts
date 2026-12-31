import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

/// Edits an exercise and compares every row with what web's `updateExercise` left
/// (AccountCases/exercise-edits.json, recorded by ios/scripts/exercise-edits.test.ts).
private struct EditCase: Sendable {
    let name: String
    let at: Int64
    let exercise: RecordKey
    let input, before: RecordValue
    let ids: [String]
    let written: [CorrectionRowKey: RecordValue]

    static func all() throws -> [EditCase] {
        let url = try XCTUnwrap(Bundle.module.resourceURL).appending(path: "AccountCases/exercise-edits.json")
        return try XCTUnwrap(RecordValue(json: Data(contentsOf: url)).elements).map { row in
            var written = [CorrectionRowKey: RecordValue]()
            for change in try XCTUnwrap(row["written"].elements) {
                let kind = try XCTUnwrap(change["kind"].text.flatMap(RecordKind.init))
                written[CorrectionRowKey(kind: kind, id: change["row"].id)] = change["row"]
            }
            return EditCase(name: try XCTUnwrap(row["name"].text), at: Int64(try XCTUnwrap(row["at"].number)),
                            exercise: try XCTUnwrap(row["exercise"].key), input: row["input"], before: row["before"],
                            ids: row["ids"].elements?.compactMap(\.text) ?? [], written: written)
        }
    }

    var program: RecordKey { before["programs"].elements![0].id }
    var stamp: TrainingWrite { TrainingWrite(at: at, ids: RecordedIDs(ids)) }

    func seed(_ tx: borrowing StoreCommand) throws -> [CorrectionRowKey: RecordValue] {
        for kind in RecordKind.allCases {
            for row in before[kind.rawValue].elements ?? [] { try tx.insert(kind, row) }
        }
        return try tx.programImage(program)
    }

    func check(_ tx: borrowing StoreCommand, seeded: [CorrectionRowKey: RecordValue], _ path: String) throws {
        let expected = seeded.merging(written) { _, new in new }
        let actual = try tx.programImage(program)
        XCTAssertEqual(Set(actual.keys), Set(expected.keys), "\(name) · \(path)")
        for (key, row) in expected {
            XCTAssertEqual(actual[key], row, "\(name) · \(path) · \(key.kind) \(key.id.string ?? "")")
        }
    }
}

private final class RecordedIDs: IDSource, @unchecked Sendable {
    private var ids: [String]
    init(_ ids: [String]) { self.ids = ids }
    func nextID() -> String { ids.isEmpty ? "not drawn on web" : ids.removeFirst() }
}

private let input: RecordValue = [
    "name": "Press", "metric": "weight_reps", "defaultSets": 3, "repRange": "8-12", "startWeight": 60,
    "restSeconds": 90, "progression": ["type": "double_progression", "unit": "kg", "increment": .numeric(2.5)],
]

private func seedPress(_ tx: borrowing StoreCommand, draft: Bool = false) throws {
    _ = try tx.createProgram(name: "Block", weeks: 2, draft: draft, stamp("p"))
    if !draft { try tx.activate("p", stamp()) }
    try tx.addDay(program: "p", name: "Upper", stamp("d"))
    try tx.addExercise(program: "p", day: "d", input: input, stamp("press"))
    try tx.addExercise(program: "p", day: "d", input: input, stamp("row"))
}

private func input(_ change: RecordValue.Fields) -> RecordValue {
    .object(input.fields!.merging(change) { _, new in new })
}

private func edit(_ tx: borrowing StoreCommand, _ change: RecordValue.Fields) throws -> CorrectionAction {
    .editExercise(program: "p", exercise: try payload(tx, .exercises, "press"), input: input(change))
}

extension WorkoutStoreTests {
    func testExerciseEditLeavesTheRowsWebLeaves() async throws {
        let cases = try EditCase.all()
        XCTAssertGreaterThan(cases.count, 25)
        for edit in cases {
            let store = try WorkoutStore(url: temporaryStoreURL())
            try await store.command(in: .local) { tx in
                let seeded = try edit.seed(tx)
                let row = try payload(tx, .exercises, edit.exercise)
                let action = CorrectionAction.editExercise(program: edit.program, exercise: row, input: edit.input)
                XCTAssertEqual(try tx.correct(action, edit.stamp)?.kind, .edited, edit.name)
                try edit.check(tx, seeded: seeded, "exercise form")
            }
        }
    }

    /// The same edits staged in Edit program and applied by its Save.
    func testExerciseEditStagedInTheProgramEditorLeavesTheSameRows() async throws {
        for edit in try EditCase.all() {
            let store = try WorkoutStore(url: temporaryStoreURL())
            try await store.command(in: .local) { tx in
                let seeded = try edit.seed(tx)
                // A quick swap belongs to its workout and isn't listed there.
                guard try payload(tx, .exercises, edit.exercise)["swapOf"] == .null else { return }
                var program = try tx.programEdit(edit.program, reviewing: tx.programLineup())
                let day = try XCTUnwrap(program.days.firstIndex { $0.exercises.contains { $0.id == edit.exercise } })
                program.days[day].edit(edit.exercise, edit.input)
                XCTAssertTrue(program.hasChanges, edit.name)
                XCTAssertFalse(program.requiresConfirmation, edit.name)
                try tx.saveProgramEdit(program, edit.stamp)
                try edit.check(tx, seeded: seeded, "program editor")
            }
        }
    }

    func testExerciseEditUndoRestoresTheSetsAndGoals() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedPress(tx)
            try tx.setGoal(program: "p", plan: "press:w2:s3", weight: 70, reps: 6, future: false, stamp("", 110))
            let before = try tx.trainingProgram("p").progress.plans.map { [$0["id"], Goals.effective($0)] }
            let receipt = try XCTUnwrap(tx.correct(edit(tx, ["defaultSets": 1, "name": "Dip"]), stamp("", 200)))
            XCTAssertEqual(receipt.subject, "Dip")
            XCTAssertEqual(try tx.trainingProgram("p").day("d", week: 1).plans.count, 4)
            try tx.correct(.undo(receipt), stamp("", 210))
            XCTAssertEqual(try tx.trainingProgram("p").progress.plans.map { [$0["id"], Goals.effective($0)] }, before)
            XCTAssertEqual(try payload(tx, .exercises, "press")["name"], "Press")
        }
    }

    func testExerciseEditRefusesAWorkoutAStaleReviewAndAnEndedProgram() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedPress(tx)
            let reviewed = try edit(tx, ["restSeconds": 30])
            // Saving the same values writes nothing and offers no Undo.
            XCTAssertNil(try tx.correct(edit(tx, [:]), stamp("", 150)))
            try tx.correct(edit(tx, ["restSeconds": 60]), stamp("", 200))
            let image = try tx.programImage("p")
            XCTAssertThrowsError(try tx.correct(reviewed, stamp("", 210))) {
                XCTAssertEqual($0 as? CorrectionError, .changed)
            }
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp("", 220))
            XCTAssertThrowsError(try tx.correct(edit(tx, ["restSeconds": 45]), stamp("", 230))) {
                XCTAssertEqual($0 as? CorrectionError, .workoutRunning)
            }
            XCTAssertEqual(try tx.programImage("p"), image)
            try tx.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target), stamp("", 240))
            try tx.changeProgram("p", action: .end, reviewing: tx.programLineup(), confirmed: true, stamp("", 250))
            XCTAssertThrowsError(try tx.correct(edit(tx, ["restSeconds": 45]), stamp("", 260))) {
                XCTAssertEqual($0 as? CorrectionError, .programEnded)
            }
        }
    }

    func testExerciseEditInADraftChangesItsSetsAndStaysADraft() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedPress(tx, draft: true)
            try tx.correct(edit(tx, ["defaultSets": 5, "restSeconds": 30]), stamp("", 200))
            let full = try tx.trainingProgram("p")
            XCTAssertEqual(full.program["draft"], true)
            XCTAssertEqual(full.day("d", week: 2).plans.count, 8)
            try tx.checkDraft("p", reviewing: tx.programLineup())
        }
    }

    func testExerciseEditStagesWithReorderArchiveRestoreAndMoreWeeks() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedPress(tx)
            let original = try payload(tx, .exercises, "press")
            var program = try tx.programEdit("p", reviewing: tx.programLineup())
            program.days[0].edit("press", input(["defaultSets": 4, "name": "Dip"]))
            program.days[0].archive("press")
            XCTAssertEqual(program.days[0].archived.first?["name"], "Dip")
            program.days[0].restore("press")
            XCTAssertEqual(program.days[0].exercises.first?["defaultSets"], 4)
            program.days[0].moveExercise("press", to: 1)
            program.length = .weeks(3)
            try tx.saveProgramEdit(program, stamp("", 300))
            let saved = try payload(tx, .exercises, "press")
            XCTAssertEqual(saved["name"], "Dip")
            XCTAssertEqual(saved["order"], 1)
            XCTAssertEqual(saved["updatedAt"], 300)
            XCTAssertEqual(try tx.trainingProgram("p").day("d", week: 3).plans.count, 7)
            // Back to the first values is no change at all.
            program = try tx.programEdit("p", reviewing: tx.programLineup())
            program.days[0].edit("press", original)
            XCTAssertTrue(program.hasChanges)
            program.days[0].edit("press", saved)
            XCTAssertFalse(program.hasChanges)
        }
    }
}
