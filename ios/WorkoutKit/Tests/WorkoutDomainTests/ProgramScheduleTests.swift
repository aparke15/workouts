import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

final class ProgramScheduleTests: XCTestCase {
    /// Feed only the starting database, clock and actions to the writer.
    /// Compare each web projection, generated ID, final record and pending mark.
    func testProgramStatesV2() async throws {
        let fixture = try Fixture.load("program-states")
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        let file = url.appending(path: "training.sqlite")
        let store = try WorkoutStore(url: file)
        let initial = fixture.initial["space"]
        try await store.command(in: .local) { tx in
            for kind in RecordKind.allCases {
                for row in initial[kind.rawValue].elements ?? [] { try tx.insert(kind, row) }
            }
        }
        let ids = Counter(offset: try XCTUnwrap(fixture.ids["setup"].elements).count)
        XCTAssertEqual(fixture.actions.count, 16)
        for step in fixture.actions {
            let op = try step.requiredString("op")
            let stamp = try TrainingWrite(at: step.ms("at"), ids: ids)
            let args = step["args"]
            let before = ids.drawn.count
            let opened = try WorkoutStore(url: file)
            do {
                let result: JSON = try await opened.command(in: .local) { tx in
                    let review = try tx.programLineup()
                    let action: ProgramAction
                    switch op {
                    case "repo.listPrograms":
                        return .array(review.schedule.entries.map {
                            ["id": .stringUnits($0.id), "name": .string($0.name), "type": .string($0.type.rawValue),
                             "status": .string($0.status.rawValue)]
                        })
                    case "repo.getActivePrograms": return .array(review.schedule.current.map { .stringUnits($0.id) })
                    case "repo.createProgram":
                        let input = args["input"]
                        return try .stringUnits(tx.createProgram(name: input.requiredString("name"),
                                                                 weeks: input.requiredInt("weeks"),
                                                                 draft: input["draft"] == true, stamp))
                    case "repo.listDrafts":
                        let drafts = try tx.programRowsForLineup(.programs).filter { $0["draft"] == true }
                        return .array(drafts.sorted { ($0["updatedAt"].number ?? 0) > ($1["updatedAt"].number ?? 0) }.map { $0["id"] })
                    case "repo.finishDraft":
                        try tx.finishDraft(XCTUnwrap(args["id"].key), makeActive: args["makeActive"] == true, reviewing: review, confirmed: true, stamp)
                        return .null
                    case "repo.setActiveProgram": action = .makeCurrent
                    case "repo.queueNext": action = .queue
                    case "repo.endProgram": action = .end
                    case "repo.reopenProgram": action = .reopen
                    case "repo.setInactive": action = .unqueue
                    case "repo.setProgramType":
                        action = .changeType(try XCTUnwrap(ProgramType(rawValue: args.requiredString("type"))))
                    default: throw DomainError("Unknown program action")
                    }
                    return try tx.changeProgram(XCTUnwrap(args["id"].key), action: action, reviewing: review,
                                                confirmed: true, stamp).map(JSON.stringUnits) ?? .null
                }
                XCTAssertEqual(step["error"], .null)
                XCTAssertEqual(result, step["result"], op)
            } catch ProgramScheduleError.invalidAction {
                XCTAssertEqual(op, "repo.finishDraft")
                XCTAssertEqual(step["error"]["message"], "that program is no longer being set up")
            }
            XCTAssertEqual(JSON.strings(Array(ids.drawn.dropFirst(before))), step["ids"])
        }
        try await compareRows(WorkoutStore(url: file), fixture.expected)
    }
}

final class JustEndedProgramTests: XCTestCase {
    private let ended: Int64 = 1_800_000_000_000
    private let day: Int64 = 86_400_000

    private func schedule(_ programs: [(id: String, status: String, endedAt: Int64?, after: String?)]) -> ProgramSchedule {
        ProgramSchedule(
            programs: programs.map { ["id": .string($0.id), "name": .string($0.id), "updatedAt": 1] },
            states: programs.map { program in
                var row: RecordValue.Fields = ["id": .string(program.id), "programId": .string(program.id),
                                               "status": .string(program.status), "updatedAt": 1]
                if let at = program.endedAt { row["endedAt"] = .integer(at) }
                if let after = program.after { row["after"] = .string(after) }
                return .object(row)
            })
    }

    func testTheLastProgramIsOfferedForFourteenDays() {
        let done = schedule([("old", "ended", ended - day, nil), ("new", "ended", ended, nil), ("spare", "inactive", nil, nil)])
        XCTAssertEqual(done.justEnded(at: ended)?.id, "new")
        XCTAssertEqual(done.justEnded(at: ended + 14 * day - 1)?.id, "new")
        XCTAssertNil(done.justEnded(at: ended + 14 * day))
    }

    func testNothingIsOfferedWhileAProgramRuns() {
        XCTAssertNil(schedule([("done", "ended", ended, nil), ("now", "active", nil, nil)]).justEnded(at: ended))
        XCTAssertNil(schedule([("done", "ended", ended, nil), ("now", "active", nil, nil), ("later", "next", nil, "now")])
            .justEnded(at: ended))
        XCTAssertNil(schedule([("spare", "inactive", nil, nil)]).justEnded(at: ended))
    }
}
