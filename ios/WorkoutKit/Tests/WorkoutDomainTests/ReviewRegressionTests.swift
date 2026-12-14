import Foundation
import XCTest

@testable import WorkoutDomain

final class ReviewRegressionTests: XCTestCase {
    func testFractionalWorkoutEditsPreserveDurationAndFixtureInput() throws {
        let original: JSON = ["startedAt": 10, "endedAt": 20, "activeMs": 7]
        let moved = try original.times.applying(["endedAt": .fraction(20.5)])
        XCTAssertEqual(moved.endedAt, 20.5)
        XCTAssertEqual(moved.activeMs, 10.5)
        XCTAssertNil(moved.problem(at: 20.5))
        XCTAssertNotNil(moved.problem(at: 20.25))
        let decoded = try JSON.object(moved.fields).times
        XCTAssertEqual(decoded, moved)
        let edited = decoded.applying(["startedAt": .fraction(10.25), "activeMs": .fraction(6.5)])
        XCTAssertEqual(edited.startedAt, 10.25)
        XCTAssertEqual(edited.activeMs, 6.5)
        XCTAssertEqual(edited.applying(["endedAt": .null]), edited)
    }

    func testCheckInWithUnpairedSurrogateSurvivesBackup() throws {
        let row = try JSON(json: Data(#"{"id":"x","updatedAt":1,"weekStart":"2026-01-04","text":"\ud800"}"#.utf8))
        let file: JSON = [
            "format": "liftlog-backup", "version": 1, "spaces": .array([]), "account": ["checkIns": .array([row])],
        ]
        let parsed = try BackupRules().parse(file, now: 2)
        XCTAssertEqual(parsed["backup"]["account"]["checkIns"], .array([row]))
        var blank = try XCTUnwrap(row.fields)
        blank["text"] = " \u{feff}\n\u{a0}"
        XCTAssertFalse(RecordKind.checkIns.isValid(.object(blank)))
    }

    func testNullGoalWeightIsComparedAsZeroOnlyWhenPresent() {
        let log: JSON = ["done": true, "actualWeight": 10, "actualReps": 8]
        XCTAssertEqual(Goals.result(metric: "weight_reps", goal: ["weight": .null, "reps": 8], log: log), "above")
        XCTAssertEqual(Goals.result(metric: "weight_reps", goal: ["reps": 8], log: log), "at")
    }

    func testSeparateObjectAndArraySupersetIDsDoNotLink() throws {
        let day = try JSON(json: Data(#"[{"supersetId":{}},{"supersetId":{}},{"supersetId":[]},{"supersetId":[]}]"#.utf8))
        XCTAssertEqual(Supersets.groups(try XCTUnwrap(day.elements)).count, 4)
    }

    private let composed = "\u{e9}"
    private let decomposed = "e\u{301}"

    func testJSONKeepsDistinctStringsAndKeysThroughReferencesAndRoundTrip() throws {
        let raw = Data(#"{"é":"\u00e9","e\u0301":"é","nested":[{"é":null,"e\u0301":81.35}],"escaped\"key":true}"#.utf8)
        let value = try JSON(json: raw)
        XCTAssertEqual(value.fields?.count, 4)
        XCTAssertEqual(value[composed], .string(composed))
        XCTAssertEqual(value[decomposed], .string(decomposed))
        XCTAssertNotEqual(value[composed], value[decomposed])
        XCTAssertEqual(Set([value[composed], value[decomposed]]).count, 2)
        XCTAssertNotEqual(JSON.object([RecordKey(composed): 1]), JSON.object([RecordKey(decomposed): 1]))
        XCTAssertEqual(value["escaped\"key"], true)
        let nested = try XCTUnwrap(value["nested"].elements?.first)
        XCTAssertTrue(nested.has(composed))
        XCTAssertEqual(nested[decomposed], .fraction(81.35))
        XCTAssertEqual(try JSON(json: value.jsonData()), value)
        let refs = References(results: [1: value])
        let patch: JSON = [
            "$ref": "step:1.result", "$without": .strings([composed]),
            "$merge": ["copied": ["$ref": .string("step:1.result." + decomposed)]],
        ]
        let resolved = try refs.resolve(patch)
        XCTAssertFalse(resolved.has(composed))
        XCTAssertEqual(resolved[decomposed], .string(decomposed))
        XCTAssertEqual(resolved["copied"], .string(decomposed))
        XCTAssertLessThan(RecordKey("😀"), RecordKey("\u{e000}"))
    }

    func testJSONRejectsTruncatedTokensAndTrailingData() {
        for raw in ["[1,]", "{\"x\":", "\"\\", "true false", "[01]", "[\"\\q\"]", String(repeating: "[", count: 130)] {
            XCTAssertThrowsError(try JSON(json: Data(raw.utf8)), raw)
        }
    }

    func testOverlayBackupAndRestoreKeepBothIDsAndUnknownFields() throws {
        let records = try JSON(
            json: Data(
                #"""
                {"programs":[
                  {"id":"é","name":"p0","weeks":2,"isTemplate":false,"updatedAt":1,"é":1,"e\u0301":2},
                  {"id":"e\u0301","name":"p1","weeks":2,"isTemplate":false,"updatedAt":1,"é":1,"e\u0301":2}
                ]}
                """#.utf8))
        let rules = BackupRules()
        let original = try XCTUnwrap(records["programs"].elements)
        let changed = try original.map { row -> JSON in
            var fields = try XCTUnwrap(row.fields)
            fields["updatedAt"] = 2
            return .object(fields)
        }
        let phone: JSON = ["programs": .array(changed)]
        let pending: Set<RecordKey> = [RecordKey("programs:" + decomposed)]
        let overlay = rules.overlay(server: records, phone: phone, pending: pending)
        XCTAssertEqual(overlay["programs"], .array([original[0], changed[1]]))
        let both = pending.union([RecordKey("programs:" + composed)])
        XCTAssertEqual(rules.overlay(server: [:], phone: phone, pending: both), phone)
        let section: JSON = ["id": .null, "role": "trainer", "name": "test", "personal": true, "records": overlay]
        let file: JSON = ["format": "liftlog-backup", "version": 1, "spaces": .array([section]), "account": [:]]
        let parsed = try rules.parse(JSON(json: file.jsonData()), now: 2)
        let restored = try XCTUnwrap(parsed["backup"]["spaces"].elements?.first)
        XCTAssertEqual(restored, section)
        let rows = try XCTUnwrap(restored["records"]["programs"].elements)
        XCTAssertEqual(rows.map { $0[composed] }, [1, 1])
        XCTAssertEqual(rows.map { $0[decomposed] }, [2, 2])
        let plan = rules.planRestore(section: restored, account: [:]) { _, _ in nil }
        XCTAssertEqual(plan["programs"], .strings([composed, decomposed]))
        XCTAssertEqual(plan["put"].elements?.count, 2)
        let trained: JSON = ["programs": .array(original), "setLogs": .array([["programId": .string(decomposed)]])]
        XCTAssertEqual(rules.clientTraining(trained)["programs"], .array([original[1]]))
        XCTAssertEqual(
            BackupRules.restoreTarget(
                section: ["id": .string(composed), "role": "client"],
                context: ["syncOn": true, "shown": ["id": .string(decomposed), "role": "client"]])["ok"], false)
    }

    func testProgramImportPreservesExactReferencesAndUnknownKeys() throws {
        let raw = Data(
            #"""
            {"format":"liftlog","version":1,
             "program":{"id":"p","name":"p","weeks":1,"isTemplate":false,"updatedAt":1,"é":1,"e\u0301":2},
             "days":[
                {"id":"é","programId":"p","name":"first","order":0,"type":"strength","updatedAt":1},
                {"id":"e\u0301","programId":"p","name":"second","order":1,"type":"strength","updatedAt":1}
             ],
             "exercises":[
                {"id":"x","dayId":"é","updatedAt":2,"deletedAt":2,"é":1,"e\u0301":2},
                {"id":"y","dayId":"e\u0301","updatedAt":2,"deletedAt":2}
             ],"setPlans":[],"setLogs":[]}
            """#.utf8)
        let file = try ProgramImport.parse(JSON(json: raw))
        let ids = Counter(offset: 0)
        let output = ProgramImport.remap(file, now: 3, ids: ids)
        let days = try XCTUnwrap(output["days"].elements)
        let exercises = try XCTUnwrap(output["exercises"].elements)
        XCTAssertEqual(ids.drawn.count, 5)
        XCTAssertNotEqual(days[0]["id"], days[1]["id"])
        XCTAssertEqual(exercises.map { $0["dayId"] }, days.map { $0["id"] })
        for row in [output["program"], exercises[0]] {
            XCTAssertEqual(row[composed], 1)
            XCTAssertEqual(row[decomposed], 2)
        }
        XCTAssertEqual(try JSON(json: output.jsonData()), output)
    }

    func testNullStartWeightParticipatesInArithmeticWhileMissingStaysAbsent() {
        var exercise: JSON.Fields = [
            "id": "e", "metric": "weight_reps", "repRange": "5", "defaultSets": 1,
            "activeFromWeek": 1, "weekSetCounts": [:], "progression": ["type": "fixed_increment", "increment": 5],
        ]
        func generate() -> [JSON] {
            Goals.generate(exercise: .object(exercise), weeks: 2, plans: [], logs: [], frozen: [], current: 1).create
        }
        XCTAssertEqual(generate().map { $0.has("goalWeight") }, [false, false])
        exercise["startWeight"] = .null
        XCTAssertEqual(generate().map { $0.fields?["goalWeight"] }, [0, 5])
    }

    func testNullAndMissingSupersetIDsStaySeparateInBothOrders() {
        let a: JSON = ["id": "a", "name": "A", "restSeconds": 90]
        let b: JSON = ["id": "b", "name": "B", "restSeconds": 120]
        let nullA: JSON = ["id": "a", "name": "A", "restSeconds": 90, "supersetId": .null]
        let nullB: JSON = ["id": "b", "name": "B", "restSeconds": 120, "supersetId": .null]
        let plans: [JSON] = [["id": "1", "exerciseId": "a"], ["id": "2", "exerciseId": "b"]]
        func after(_ day: [JSON]) -> JSON {
            Supersets.afterSet(day: day, plans: plans, logged: [], plan: plans[0], done: true)
        }
        for day in [[a, nullB], [nullA, b], [a, b]] {
            XCTAssertEqual(Supersets.groups(day).count, 2)
            XCTAssertTrue(Supersets.labels(day).isEmpty)
            XCTAssertEqual(after(day), ["rest": ["seconds": 90, "label": "A"], "cheer": true])
        }
        let ids = Counter(offset: 0)
        let linked = Supersets.linkToNext([nullA, b], at: 0, link: true, ids: ids)
        XCTAssertEqual(linked.map(\.0), ["a", "b"])
        XCTAssertEqual(ids.drawn.count, 1)
        XCTAssertEqual(linked.map(\.1), [RecordKey(ids.drawn[0]), RecordKey(ids.drawn[0])])
        XCTAssertEqual(after([nullA, nullB]), ["rest": "stop", "next": "b", "cheer": true])
        XCTAssertEqual(
            Supersets.groups([["supersetId": .string(composed)], ["supersetId": .string(decomposed)]]).count, 2)
    }

    func testFractionalTimesOrderWithinMillisecondAndKeepDistinctIDs() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let dates = LocalDates(calendar: calendar)
        let names: [JSON] = [["id": .string(composed), "name": "p0"], ["id": .string(decomposed), "name": "p1"]]
        let exercises: [JSON] = names.map { ["id": $0["id"], "dayId": $0["id"]] }
        let workouts: [JSON] = names.enumerated().map { i, row in
            [
                "id": row["id"], "programId": row["id"], "dayId": row["id"], "week": 1, "startedAt": 0,
                "endedAt": .fraction(i == 0 ? 1000.75 : 1000.5), "activeMs": 1, "updatedAt": 1,
            ]
        }
        var logs: [JSON] = names.enumerated().map { i, row in
            [
                "id": row["id"], "exerciseId": row["id"], "programId": row["id"], "week": 2, "done": true,
                "setPlanId": row["id"], "date": .fraction(i == 0 ? 100.75 : 100.5), "updatedAt": 1,
            ]
        }
        XCTAssertTrue(workouts.allSatisfy(RecordKind.workouts.isValid))
        XCTAssertTrue(logs.allSatisfy(RecordKind.setLogs.isValid))
        func training() -> [(String, [JSON])] {
            dates.trainingByDay(programs: names, days: names, exercises: exercises, workouts: workouts, logs: logs)
        }
        let days = training()
        XCTAssertEqual(days.map(\.0), ["1970-1-1"])
        XCTAssertEqual(days.first?.1.map { $0["programName"] }, ["p1", "p0", "p1", "p0"])
        XCTAssertEqual(days.first?.1.map { $0["dayName"] }, ["p1", "p0", "p1", "p0"])
        var extra = try XCTUnwrap(logs[0].fields)
        extra["date"] = .fraction(100.25)
        extra["setPlanId"] = .string(decomposed)
        logs.append(.object(extra))
        XCTAssertEqual(training().first?.1.suffix(2).map { $0["sets"] }, [2, 1])
        extra["date"] = .fraction(86_399_999.9)
        extra["week"] = 3
        logs.append(.object(extra))
        XCTAssertEqual(training().map(\.0), ["1970-1-1"])
        XCTAssertEqual(training().first?.1.count, 5)
    }
}

extension ReviewRegressionTests {
    func testLoneSurrogatesStayDistinctThroughBackupAndFailLossyStringConversion() throws {
        let raw = Data(
            #"""
            {"programs":[
              {"id":"\ud800","name":"p","weeks":1,"isTemplate":false,"updatedAt":1,
               "\ud800":"\udc00","\ud801":2,"�":3,"nested":{"\udfff":["\ud834\udd1e","start\"𝄞\ud800!"]}},
              {"id":"\ud801","name":"p","weeks":1,"isTemplate":false,"updatedAt":1},
              {"id":"�","name":"p","weeks":1,"isTemplate":false,"updatedAt":1}
            ]}
            """#.utf8)
        let records = try JSON(json: raw)
        let rows = try XCTUnwrap(records["programs"].elements)
        let ids: [RecordKey] = [RecordKey(utf16: [0xd800]), RecordKey(utf16: [0xd801]), "�"]
        XCTAssertEqual(rows.map(\.id), ids)
        XCTAssertEqual(rows[0].fields?[ids[0]], .stringUnits(RecordKey(utf16: [0xdc00])))
        XCTAssertEqual(rows[0].fields?[ids[1]], 2)
        XCTAssertEqual(rows[0].fields?[ids[2]], 3)
        let nested = try XCTUnwrap(rows[0]["nested"].fields?[RecordKey(utf16: [0xdfff])]?.elements)
        XCTAssertEqual(nested[0], "𝄞")
        XCTAssertEqual(nested[1].key?.units, Array("start\"𝄞".utf16) + [0xd800, 33])
        XCTAssertThrowsError(try ids[0].requireString()) { error in
            XCTAssertEqual(error as? DomainError, DomainError("ID contains an unpaired UTF-16 surrogate"))
        }
        XCTAssertEqual(try ids[2].requireString(), "�")
        let rules = BackupRules()
        let overlay = rules.overlay(server: [:], phone: records, pending: Set(ids.map { "programs:" + $0 }))
        XCTAssertEqual(overlay, records)
        let section: JSON = ["id": .null, "role": "trainer", "name": "test", "personal": true, "records": overlay]
        let file: JSON = ["format": "liftlog-backup", "version": 1, "spaces": .array([section]), "account": [:]]
        let parsed = try rules.parse(JSON(json: file.jsonData()), now: 2)
        let restored = try XCTUnwrap(parsed["backup"]["spaces"].elements?.first)
        XCTAssertEqual(restored, section)
        XCTAssertEqual(parsed["skipped"]["invalid"], 0)
        let plan = rules.planRestore(section: restored, account: [:]) { _, id in id == ids[1] ? rows[1] : nil }
        XCTAssertEqual(plan["programs"], .array([rows[0]["id"], rows[2]["id"]]))
        XCTAssertEqual(plan["space"]["same"], 1)
        XCTAssertEqual(plan["space"]["added"], 2)
    }

    func testRawDayIDsRemapWithoutRepairingReferences() throws {
        let raw = Data(
            #"""
            {"format":"liftlog","version":1,
             "program":{"id":"p","name":"p","weeks":1,"isTemplate":false,"updatedAt":1},
             "days":[{"id":"\ud800","deletedAt":1,"updatedAt":1},
                     {"id":"\ud801","deletedAt":1,"updatedAt":1},
                     {"id":"�","deletedAt":1,"updatedAt":1}],
             "exercises":[{"id":"x","dayId":"\ud800","deletedAt":1,"updatedAt":1},
                          {"id":"y","dayId":"\ud801","deletedAt":1,"updatedAt":1},
                          {"id":"z","dayId":"�","deletedAt":1,"updatedAt":1}],
             "setPlans":[],"setLogs":[]}
            """#.utf8)
        let file = try ProgramImport.parse(JSON(json: raw))
        let output = ProgramImport.remap(file, now: 3, ids: Counter(offset: 0))
        let days = try XCTUnwrap(output["days"].elements)
        XCTAssertEqual(Set(days.map(\.id)).count, 3)
        XCTAssertEqual(output["exercises"].elements?.map { $0["dayId"] }, days.map { $0["id"] })
        let exerciseID = try XCTUnwrap(file["days"].elements?.first?["id"])
        let slot: JSON = ["exerciseId": exerciseID, "week": 1, "setNumber": 2]
        XCTAssertEqual(RecordKind.setPlans.slotID(of: slot)?.units, [0xd800] + Array(":w1:s2".utf16))
    }

    func testProgressAndRestUseExactExerciseAndPlanKeys() {
        let days: [JSON] = [["id": .string(composed), "order": 1], ["id": .string(decomposed), "order": 2]]
        let exercises: [JSON] = days.map { ["id": $0["id"], "dayId": $0["id"], "restSeconds": 90, "name": "A"] }
        let plans: [JSON] = days.map { ["id": $0["id"], "exerciseId": $0["id"], "week": 1] }
        let progress = ProgramProgress(
            weeks: 2, days: days, exercises: exercises, plans: plans, logs: [["setPlanId": .string(composed)]])
        XCTAssertTrue(progress.complete(day: RecordKey(composed), week: 1))
        XCTAssertEqual(progress.nextDay(week: 1), days[1])
        XCTAssertEqual(progress.currentWeek, 1)
        let result = Supersets.afterSet(
            day: exercises, plans: plans, logged: [RecordKey(composed)], plan: plans[1], done: true)
        XCTAssertEqual(result, ["rest": "stop", "cheer": true])
    }
}
