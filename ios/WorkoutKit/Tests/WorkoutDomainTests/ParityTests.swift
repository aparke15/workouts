import XCTest

@testable import WorkoutDomain

struct FixtureFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

final class ParityTests: XCTestCase {
    /// No differences approved. Any future exception must name one case, step,
    /// exact replacement outcome, reason and #118 approval. Never skip a step.
    private let exceptions: [String: (outcome: JSON, reason: String)] = [:]

    func testReplayV2() throws {
        let manifest = try Fixture.load(Manifest.self, "manifest")
        XCTAssertEqual(manifest.format, "workout-guy-parity-manifest")
        XCTAssertEqual(manifest.formatVersion, 2)
        XCTAssertEqual(manifest.kindOrder, RecordKind.allCases.map(\.rawValue))
        let operations = Set(manifest.operations.map(\.op))
        XCTAssertTrue(Registry.deferred.isSubset(of: operations))
        XCTAssertEqual(operations.count, manifest.operations.count)
        XCTAssertEqual(Set(manifest.cases.map(\.name)).count, manifest.cases.count)
        var counts = [String: Int]()
        var replayed = 0
        var skipped = 0
        var used = Set<String>()
        for entry in manifest.cases {
            XCTAssertEqual(entry.file, "v2/cases/\(entry.name).json")
            let fixture = try Fixture.load(Fixture.self, entry.name)
            XCTAssertEqual(fixture.name, entry.name)
            XCTAssertEqual(fixture.format, "workout-guy-parity-case")
            XCTAssertEqual(fixture.formatVersion, 2)
            let steps = fixture.setup + fixture.actions
            XCTAssertEqual(steps.count, entry.steps)
            var replay = Replay(
                dates: try fixture.localDates(), backup: BackupRules(kindOrder: manifest.kindOrder),
                training: TrainingInputs(initial: fixture.initial), rows: fixture.initial)
            var refs = References()
            var offset = 0
            var deferred = [String: Int]()
            for (index, step) in steps.enumerated() {
                let n = index + 1
                let op = try step.requiredString("op")
                let at = try step.ms("at")
                let key = "\(entry.name)#\(n)"
                let context = "\(key) \(op)"
                XCTAssertEqual(try step.requiredInt("step"), n, context)
                guard operations.contains(op) else { throw FixtureFailure(context) }
                counts[op, default: 0] += 1
                let args = try refs.resolve(step["args"])
                if ["fixture.failAfter", "undo.undoable"].contains(op) {
                    XCTAssertTrue(operations.contains(try args.requiredString("op")), context)
                }
                let ids = Counter(offset: offset)
                offset += try XCTUnwrap(step["ids"].elements).count
                if Registry.deferred.contains(op) {
                    deferred[op, default: 0] += 1
                    if index >= fixture.setup.count { try replay.observe(op, args, step, at: at) }
                } else {
                    replayed += 1
                    let outcome: JSON
                    do {
                        outcome = ["result": try replay.run(op, args, at: at, ids: ids)]
                    } catch let error as DomainError {
                        outcome = ["error": ["name": "Error", "message": .string(error.message)]]
                    }
                    var expected = JSON.object(step.selecting(["result", "error"]))
                    if let exception = exceptions[key] {
                        XCTAssertFalse(exception.reason.isEmpty)
                        XCTAssertNotEqual(exception.outcome, expected)
                        used.insert(key)
                        expected = exception.outcome
                    }
                    XCTAssertEqual(outcome, expected, context)
                    XCTAssertEqual(JSON.strings(ids.drawn), step["ids"], context)
                }
                refs.results[n] = step.fields?["result"]
                if let checkpoint = fixture.checkpoints.first(where: { $0.afterStep == n }) {
                    replay.rows = checkpoint.rows
                }
            }
            XCTAssertEqual(
                offset,
                try XCTUnwrap(fixture.ids["setup"].elements).count + (fixture.ids["actions"].elements?.count ?? 0))
            for records in replay.imports {
                let pid = records["program"]["id"]
                for kind in ProgramImport.exported {
                    let stored = try XCTUnwrap(fixture.expected["space"][kind.rawValue].elements).filter {
                        kind.program(of: $0) == pid.text
                    }
                    let mapped =
                        kind == .programs ? [records["program"]] : try XCTUnwrap(records[kind.rawValue].elements)
                    XCTAssertEqual(mapped.sorted { $0.id < $1.id }, stored, "\(entry.name) \(kind)")
                }
            }
            let missed = deferred.values.reduce(0, +)
            skipped += missed
            let names = deferred.keys.sorted().map { "\($0) ×\(deferred[$0]!)" }.joined(separator: ", ")
            print("Parity \(entry.name) | \(steps.count-missed) replayed | \(missed) skipped | \(names)")
        }
        XCTAssertEqual(used, Set(exceptions.keys))
        XCTAssertEqual(counts, Dictionary(uniqueKeysWithValues: manifest.operations.map { ($0.op, $0.steps) }))
        let ported = operations.subtracting(Registry.deferred)
        print(
            "Parity v2 | \(ported.count)/\(operations.count) operations | \(replayed) replayed | \(skipped) skipped | \(used.count) exceptions"
        )
        XCTAssertEqual(ported.count, 48)
        XCTAssertEqual(replayed, 439)
    }
}
