import Foundation
@testable import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

private let newYork: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: CoachingFixtures.zone)!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar
}()

private let rules = ClientOverviewRules(calendar: newYork)
private let now = CoachingFixtures.now

/// Rows as the fixture server holds them for one space.
private func records(_ space: String, _ server: SyntheticCoachingServer = CoachingFixtures.server()) -> ClientRecords {
    ClientRecords(programs: server.rows(space, .programs), states: server.rows(space, .programStates),
                  days: server.rows(space, .days), exercises: server.rows(space, .exercises),
                  workouts: server.rows(space, .workouts), logs: server.rows(space, .setLogs),
                  notes: server.rows(space, .exerciseNotes), replies: server.rows(space, .noteReplies))
}

private final class Counter: IDSource {
    private let source = SyntheticIDs(prefix: "n")
    func nextID() -> String { source.nextID() }
}

final class CoachingRuleTests: XCTestCase {
    func testWeeksRunSundayToSaturdayInLocalTime() {
        let dates = CoachingCalendar(calendar: newYork)
        XCTAssertEqual(dates.weekStartKey(now), "2026-12-13")
        XCTAssertEqual(dates.previousWeekKey("2026-12-13"), "2026-12-06")
        // Saturday 23:30 in New York is already Sunday in UTC.
        XCTAssertEqual(dates.weekStartKey(1_797_136_200_000), "2026-12-06")
        // Across the November daylight-saving change.
        XCTAssertEqual(dates.previousWeekKey("2026-11-08"), "2026-11-01")
        XCTAssertEqual(dates.dayStart(fromKey: "2026-12-6"), dates.dayStart(fromKey: "2026-12-06"))
        XCTAssertNil(dates.dayStart(fromKey: "2026-12"))
    }

    func testSamSummaryMatchesWebOverview() {
        let summary = rules.summarize(records("space-sam"), now: now)
        XCTAssertEqual(summary.weeks, [0, 0, 2, 1])
        XCTAssertEqual(summary.lastTrained, CoachingCalendar(calendar: newYork).dayStart(fromKey: "2026-12-14"))
        XCTAssertEqual(summary.lastWeek, ClientSummary.Adherence(planned: 2, done: 2))
        XCTAssertEqual(summary.active, [ClientSummary.Active(name: "Sam strength", type: .strength)])
        XCTAssertEqual(summary.flags, [.notes(1)])
        XCTAssertEqual(summary.flags.map(\.text), ["1 note to answer"])
    }

    func testRileyIsFlaggedForMissedDaysAndAnEndingProgram() {
        let summary = rules.summarize(records("space-riley"), now: now)
        XCTAssertEqual(summary.weeks, [1, 0, 0, 0])
        XCTAssertEqual(summary.lastWeek, ClientSummary.Adherence(planned: 3, done: 0))
        XCTAssertEqual(summary.flags, [.missed(missed: 3, planned: 3),
                                       .ending(type: .strength, name: "Riley base", weeksLeft: 0)])
        XCTAssertEqual(summary.flags.map(\.text), ["missed 3 days last week",
                                                   "Riley base is in its last week, nothing queued"])
    }

    func testAReplyAnswersANoteUntilTheNoteChanges() {
        var r = records("space-sam")
        let note = r.notes[0]
        let exercise = r.exercises.first { $0.id == "e-sam-press" }!
        let reply = NoteReplies.write("Drop it 5%", exercise: exercise, week: 5, existing: nil, at: now)!
        r.replies = [reply]
        XCTAssertEqual(rules.notesToAnswer(r, now: now), 0)
        XCTAssertFalse(NoteThread(week: 5, note: note, reply: reply).waiting)
        var edited = note.fields!
        edited["updatedAt"] = .integer(now + 1)
        r.notes = [.object(edited)]
        XCTAssertEqual(rules.notesToAnswer(r, now: now + 1), 1)
        // Older than a week, or a deleted program: nothing to answer.
        XCTAssertEqual(rules.notesToAnswer(r, now: now + 8 * CoachingCalendar.dayMs), 0)
        var program = r.programs[0].fields!
        program["deletedAt"] = .integer(now)
        r.programs = [.object(program)]
        XCTAssertEqual(rules.notesToAnswer(r, now: now + 1), 0)
    }

    func testReplyWritesFollowSetNoteReply() {
        let exercise = CoachingFixtures.exercise("e", program: "p", day: "d", "Row", at: 1)
        XCTAssertNil(NoteReplies.write("   ", exercise: exercise, week: 2, existing: nil, at: 5))
        let first = NoteReplies.write("  Keep elbows in \n", exercise: exercise, week: 2, existing: nil, at: 5)!
        XCTAssertEqual(first["id"], "e:w2:reply")
        XCTAssertEqual(first["text"], "Keep elbows in")
        XCTAssertTrue(RecordKind.noteReplies.isValid(first))
        XCTAssertNil(NoteReplies.write("Keep elbows in", exercise: exercise, week: 2, existing: first, at: 6))
        let changed = NoteReplies.write("Slower", exercise: exercise, week: 2, existing: first, at: 7)!
        XCTAssertEqual(changed["createdAt"], 5)
        XCTAssertEqual(changed["updatedAt"], 7)
        let deleted = NoteReplies.write("", exercise: exercise, week: 2, existing: changed, at: 8)!
        XCTAssertEqual(deleted["deletedAt"], 8)
        XCTAssertEqual(deleted["text"], "")
        XCTAssertTrue(RecordKind.noteReplies.isValid(deleted))
        let long = String(repeating: "x", count: Limits.exerciseNote + 10)
        XCTAssertEqual(NoteReplies.write(long, exercise: exercise, week: 2, existing: nil, at: 9)?["text"].key?.units.count,
                       Limits.exerciseNote)
    }

    func testCheckInWritesAndLatest() {
        let dates = CoachingCalendar(calendar: newYork)
        var values = CheckInValues()
        XCTAssertFalse(CheckIns.hasAnything(values))
        XCTAssertNil(CheckIns.write(values, weekStart: "2026-12-13", existing: nil, at: 1))
        values[.sleep] = 4
        values[.energy] = 9 // out of range: ignored
        values.text = "  ok  "
        let row = CheckIns.write(values, weekStart: "2026-12-13", existing: nil, at: 10)!
        XCTAssertEqual(row["id"], "checkin-2026-12-13")
        XCTAssertEqual(row["text"], "ok")
        XCTAssertEqual(row["energy"], .null)
        XCTAssertTrue(RecordKind.checkIns.isValid(row))
        XCTAssertEqual(CheckIns.ratingsLine(CheckIns.values(of: row)), "sleep 4")
        XCTAssertNil(CheckIns.write(CheckIns.values(of: row), weekStart: "2026-12-13", existing: row, at: 11))
        let deleted = CheckIns.write(CheckInValues(), weekStart: "2026-12-13", existing: row, at: 12)!
        XCTAssertEqual(deleted["deletedAt"], 12)
        XCTAssertEqual(deleted["createdAt"], 10)

        let last = CoachingFixtures.checkIn("2026-12-06", sleep: 3, soreness: 3, energy: 3, text: "", at: 1)
        XCTAssertEqual(CheckIns.latest([last], now: now, calendar: dates), CheckInReading(row: last, thisWeek: false))
        XCTAssertEqual(CheckIns.latest([last, row], now: now, calendar: dates)?.thisWeek, true)
        XCTAssertNil(CheckIns.latest([deleted], now: now, calendar: dates))
    }

    func testInviteCodesNormalizeLikeJoinSpace() {
        XCTAssertEqual(InviteCode.normalized(" A1b2-C3d4 e5f6_a7b8 "), "a1b2c3d4e5f6a7b8")
        XCTAssertTrue(InviteCode.isComplete("a1b2-c3d4-e5f6-a7b8"))
        XCTAssertFalse(InviteCode.isComplete("a1b2-c3d4-e5f6"))
        XCTAssertFalse(InviteCode.isComplete("ａ1b2c3d4e5f6a7b8")) // fullwidth letters are not ASCII
        XCTAssertEqual(InviteCode.grouped("a1b2c3d4e5f6a7b8"), "a1b2-c3d4-e5f6-a7b8")
        XCTAssertEqual(InviteCode.daysLeft(now + 36 * 3_600_000, now: now), 2)
        XCTAssertTrue(InviteCode.expired(now - 1, now: now))
        XCTAssertEqual(InviteCode.instructions(name: "Jordan", expiresAt: now + CoachingCalendar.dayMs, now: now),
                       "send Jordan this invite code. it works once and expires in 1 day.")
    }

    func testPolicyNeverWidensServerRoles() {
        let client = CoachingSpace(id: "s", name: "S", role: .client, personal: false, members: 2)
        let coach = CoachingSpace(id: "s", name: "S", role: .trainer, personal: false, members: 2)
        let mine = CoachingSpace(id: "m", name: "M", role: .trainer, personal: true, members: 1)
        XCTAssertFalse(CoachingPolicy.mayWrite(.noteReplies, in: client))
        XCTAssertTrue(CoachingPolicy.mayWrite(.exerciseNotes, in: client))
        XCTAssertFalse(CoachingPolicy.mayWrite(.exerciseNotes, in: coach))
        XCTAssertTrue(CoachingPolicy.mayWrite(.noteReplies, in: coach))
        XCTAssertFalse(CoachingPolicy.mayWrite(.noteReplies, in: mine))
        XCTAssertFalse(CoachingPolicy.trainerMayRead(.bodyEntries, bodyShared: false, checkInsShared: true))
        XCTAssertFalse(CoachingPolicy.trainerMayRead(.checkIns, bodyShared: true, checkInsShared: false))
        XCTAssertFalse(CoachingPolicy.trainerMayRead(.accountSettings, bodyShared: true, checkInsShared: true))
        XCTAssertFalse(CoachingPolicy.trainerMayRead(.timers, bodyShared: true, checkInsShared: true))
        XCTAssertTrue(CoachingPolicy.clientMayPush(.programs, ["id": "one-offs"]))
        XCTAssertFalse(CoachingPolicy.clientMayPush(.exercises, ["id": "e", "programId": "p"]))
        XCTAssertTrue(CoachingPolicy.mayAssign(from: mine, accountType: .trainer))
        XCTAssertFalse(CoachingPolicy.mayAssign(from: client, accountType: .trainer))
        XCTAssertFalse(CoachingPolicy.mayAssign(from: mine, accountType: .individual))
        XCTAssertEqual(CoachingSpaces.assignable([client, coach, mine], shown: "x", accountType: .trainer), [coach])
        XCTAssertEqual(CoachingSpaces.assignable([client, coach, mine], shown: "s", accountType: .trainer), [])
        XCTAssertEqual(client.label, "training with your trainer")
        XCTAssertEqual(coach.label, "S (client)")
        XCTAssertEqual(mine.label, "my programs")
    }

    private func averySource() -> AssignmentSource {
        let server = CoachingFixtures.server()
        return AssignmentSource(program: server.rows("avery-home", .programs)[0], days: server.rows("avery-home", .days),
                                exercises: server.rows("avery-home", .exercises), plans: [])
    }

    func testAssignmentCopyStartsFreshWithoutTagsOrWeights() throws {
        var source = averySource()
        var program = source.program.fields!
        program["tags"] = .strings(["library"])
        program["endedAt"] = .integer(5)
        source = AssignmentSource(program: .object(program), days: source.days, exercises: source.exercises, plans: [])
        let kept = try ProgramAssignment.copy(source, name: "  For Sam  ", keepWeights: true, at: now, ids: Counter())
        XCTAssertEqual(kept.program["name"], "For Sam")
        XCTAssertEqual(kept.program["tags"], .null)
        XCTAssertFalse(kept.program.has("endedAt"))
        XCTAssertEqual(kept.program["isTemplate"], false)
        XCTAssertEqual(kept.program.id, "n-1")
        XCTAssertEqual(kept.days.map(\.id), ["n-2"])
        XCTAssertEqual(kept.exercises.map { $0["dayId"] }, ["n-2", "n-2"])
        XCTAssertEqual(kept.exercises.map { $0["startWeight"] }, [60, 45])
        // Two sets for six weeks, per exercise, from week 1.
        XCTAssertEqual(kept.setPlans.count, 24)
        XCTAssertEqual(kept.setPlans.first?["id"], "n-3:w1:s1")
        XCTAssertEqual(kept.setPlans.first?["goalWeight"], 60)
        XCTAssertEqual(kept.rows.last?.kind, .programs)

        let cleared = try ProgramAssignment.copy(source, name: "For Sam", keepWeights: false, at: now, ids: Counter())
        XCTAssertEqual(cleared.exercises.map { $0.has("startWeight") }, [false, false])
        XCTAssertTrue(cleared.setPlans.allSatisfy { $0["goalWeight"] == .null })
        XCTAssertThrowsError(try ProgramAssignment.copy(source, name: "  ", keepWeights: true, at: now, ids: Counter()))
    }

    /// Two live plans with a goal set by hand for the same set: the client gets the one chosen last.
    func testAssignmentCopyKeepsTheGoalChosenLastForEachSet() throws {
        let base = averySource()
        let ex = try XCTUnwrap(base.exercises.first)
        func plan(_ id: String, _ weight: Int64, at: Int64, updated: Int64) -> RecordValue {
            ["id": .string(id), "programId": ex["programId"], "exerciseId": ex["id"], "week": 2, "setNumber": 1,
             "createdAt": 1, "updatedAt": .integer(updated), "overrideAt": .integer(at),
             "override": ["weight": .integer(weight), "reps": 5, "propagate": false]]
        }
        let plans = [plan("a", 90, at: 200, updated: 200), plan("b", 70, at: 100, updated: 900)]
        for order in [plans, plans.reversed()] {
            let source = AssignmentSource(program: base.program, days: base.days, exercises: base.exercises, plans: order)
            let kept = try ProgramAssignment.copy(source, name: "Sam", keepWeights: true, at: now, ids: Counter())
            XCTAssertEqual(kept.setPlans.count, 24)
            XCTAssertEqual(Set(kept.setPlans.map(\.id)).count, 24)
            XCTAssertEqual(kept.setPlans.filter { $0.has("override") }.map { $0["override"]["weight"] }, [90])
            let cleared = try ProgramAssignment.copy(source, name: "Sam", keepWeights: false, at: now, ids: Counter())
            XCTAssertFalse(cleared.setPlans.contains { $0.has("override") })
        }
    }

    // The web trainer overview and assignToSpaces consume the same fixture
    // in scripts/ios-library/assignment-order.test.ts. The key "b" belongs
    // to the ended program. A higher deleted key must never win.
    func testAssignmentAndOverviewUseTheSameLiveStateKeysInBothOrders() throws {
        let url = try XCTUnwrap(Bundle.module.resourceURL).appending(path: "AccountCases/assignment-order.json")
        let input = try RecordValue(json: Data(contentsOf: url))
        let at = Int64(try XCTUnwrap(input["at"].int))
        let programs = try XCTUnwrap(input["programs"].elements)
        let states = try XCTUnwrap(input["states"].elements)
        let name = try XCTUnwrap(input["active"].text)
        let copy = AssignmentCopy(program: input["copy"], days: [], exercises: [], setPlans: [])
        XCTAssertTrue(programs.allSatisfy { RecordKind.programs.isValid($0) })
        XCTAssertTrue(states.allSatisfy { RecordKind.programStates.isValid($0) })
        for order in [states, Array(states.reversed())] {
            let overview = rules.summarize(ClientRecords(programs: programs, states: order), now: at)
            XCTAssertEqual(overview.active, [ClientSummary.Active(name: name, type: .strength)])
            for mode in AssignMode.allCases {
                let plan = try ProgramAssignment.plan(copy, theirPrograms: programs, theirStates: order,
                                                      mode: mode, at: at)
                XCTAssertFalse(plan.promoted)
                XCTAssertEqual(plan.states, try XCTUnwrap(input[mode.rawValue].elements), mode.rawValue)
                XCTAssertFalse(plan.states.contains { $0.id == "b" })
            }
        }
    }

    func testAssignmentModesMatchAssignTransition() throws {
        let copy = try ProgramAssignment.copy(averySource(), name: "Block", keepWeights: true, at: now, ids: Counter())
        let sam = records("space-sam")
        let queued = try ProgramAssignment.plan(copy, theirPrograms: sam.programs, theirStates: sam.states, mode: .next, at: now)
        XCTAssertFalse(queued.promoted)
        XCTAssertEqual(queued.states.map { [$0["programId"], $0["status"], $0["after"]] },
                       [[copy.program["id"], "next", "p-sam"]])
        XCTAssertEqual(queued.rows.suffix(2).map(\.kind), [.programs, .programStates])

        let activated = try ProgramAssignment.plan(copy, theirPrograms: sam.programs, theirStates: sam.states,
                                                   mode: .activate, at: now)
        XCTAssertEqual(activated.states.map { [$0["id"], $0["status"]] }, [["p-sam", "inactive"], [copy.program["id"], "active"]])
        XCTAssertEqual(activated.states.first?["createdAt"], sam.states.first?["createdAt"])
        XCTAssertEqual(activated.displaced.map(\.id), ["p-sam"])

        let empty = try ProgramAssignment.plan(copy, theirPrograms: [], theirStates: [], mode: .next, at: now)
        XCTAssertTrue(empty.promoted)
        XCTAssertEqual(empty.states.map { $0["status"] }, ["active"])

        let waiting = try ProgramAssignment.plan(copy, theirPrograms: sam.programs, theirStates: sam.states,
                                                 mode: .inactive, at: now)
        XCTAssertTrue(waiting.states.isEmpty)
        XCTAssertEqual(waiting.batches.flatMap { $0 }.count, waiting.rows.count)
        XCTAssertTrue(waiting.batches.allSatisfy { $0.count <= ProgramAssignment.batch })
    }

    func testNeedsAttentionOrder() {
        func summary(_ flags: Int, _ last: Int64?) -> ClientSummary {
            ClientSummary(lastTrained: last, weeks: [], active: [], lastWeek: nil,
                          flags: Array(repeating: .notes(1), count: flags))
        }
        let rows: [(String, ClientSummary?)] = [("b", summary(0, 5)), ("a", summary(1, 9)), ("c", nil), ("d", summary(1, 2))]
        XCTAssertEqual(ClientOverviewRules.sortNeedsAttention(rows, name: { $0.0 }, summary: { $0.1 }).map { $0.0 }, ["d", "a", "c", "b"])
        XCTAssertEqual(ClientOverviewRules.sortQuietest(rows, name: { $0.0 }, summary: { $0.1 }).map { $0.0 }, ["c", "d", "b", "a"])
        let ties: [(String, ClientSummary?)] = [("riley", summary(2, 5)), ("Casey", summary(0, 5)), ("sam", summary(0, nil))]
        XCTAssertEqual(ClientOverviewRules.sortQuietest(ties, name: { $0.0 }, summary: { $0.1 }).map { $0.0 }, ["sam", "Casey", "riley"])
        XCTAssertEqual(rules.sinceLabel(rules.dates.startOfDay(now), now: now), "today")
        XCTAssertEqual(rules.sinceLabel(rules.dates.startOfDay(now - CoachingCalendar.dayMs), now: now), "yesterday")
        XCTAssertEqual(rules.sinceLabel(rules.dates.startOfDay(now - 20 * CoachingCalendar.dayMs), now: now), "2 weeks ago")
    }

    func testCopyNamesWhoKeepsWhat() {
        let trainer = CoachingSpace(id: "s", name: "Avery", role: .client, personal: false,
                                    trainerEmail: "avery@trainer.test", members: 2)
        let client = CoachingSpace(id: "s", name: "Sam", role: .trainer, personal: false, members: 2)
        XCTAssertEqual(CoachingCopy.leave(trainer),
                       "leave avery@trainer.test? you'll stop seeing their program here. they keep the program and the sets you've logged.")
        XCTAssertEqual(CoachingCopy.remove(client),
                       "remove Sam? they lose access to this program. it stays here, with a new invite code.")
        XCTAssertEqual(CoachingCopy.delete(client),
                       "delete Sam's space? its programs and every logged set are deleted for both of you. this can't be undone.")
        // No coaching error ever carries a record, address or server text.
        let all: [CoachingError] = [.locked, .stale, .offline, .denied, .notAllowed, .notFound, .invalidName, .invalidCode,
                                    .expiredCode, .usedCode, .tooManyCodes, .refused(.checkIns), .unsentChanges(2),
                                    .needsConfirmation, .unavailable, .longName, .tooManyClients, .activeWorkout, .busy,
                                    .departuresUnavailable, .departureRefused, .departureUnconfirmed]
        XCTAssertTrue(all.allSatisfy { !$0.message.contains("@") && !$0.message.contains("Felt strong") })
        struct Provider: Error { let text = "relation \"records\" violates row-level security for sam@client.test" }
        XCTAssertEqual(CoachingError.from(Provider()) as? CoachingError, .unavailable)
    }

    func testLibraryFollowsTheShownRole() {
        let home = CoachingSpace(id: "h", name: "Avery", role: .trainer, personal: true, members: 1)
        let client = CoachingSpace(id: "c", name: "Sam", role: .trainer, personal: false, members: 2)
        let trainer = CoachingSpace(id: "t", name: "Avery", role: .client, personal: false,
                                    trainerEmail: "avery@trainer.test", members: 2)
        XCTAssertTrue(CoachingPolicy.showsTagFilter(in: nil))
        XCTAssertTrue(CoachingPolicy.showsTagFilter(in: home))
        XCTAssertTrue(CoachingPolicy.showsTagFilter(in: trainer))
        XCTAssertFalse(CoachingPolicy.showsTagFilter(in: client))
        XCTAssertFalse(CoachingPolicy.showsNoteThread(in: nil))
        XCTAssertFalse(CoachingPolicy.showsNoteThread(in: home))
        XCTAssertTrue(CoachingPolicy.showsNoteThread(in: client))
        XCTAssertTrue(CoachingPolicy.showsNoteThread(in: trainer))
        XCTAssertTrue(CoachingPolicy.repliesInstead(in: client))
        XCTAssertFalse(CoachingPolicy.repliesInstead(in: trainer))
        XCTAssertEqual(CoachingCopy.deleteProgram("Sam strength", in: client),
                       "delete Sam strength? its workouts and logged sets will disappear from the calendar, progress and your overview of this client. to keep them, end the program instead.")
        XCTAssertEqual(CoachingCopy.deleteProgram("Strength block", in: home),
                       "delete Strength block? its workouts and logged sets will disappear from the calendar and progress. to keep them, end the program instead.")
    }
}
