import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

private typealias JSON = RecordValue

// Goals set by hand on one phone while another works its goals out (#109,
// #111, docs/adr/0012), like src/sync/goal-times.test.ts on the web.

/// One space's records, stored the way push_records in supabase/schema.sql
/// does it. `merges` is false for a database from before goals had a time,
/// which keeps the newer row whole.
private actor GoalTimeServer: SyncTransport {
    let merges: Bool
    private var rows = [RecordValue: RecordValue]()
    private var head: Int64 = 0
    private var now: Int64 = 0

    init(merges: Bool) { self.merges = merges }

    func tick(_ time: Int64) { now = time }

    var plans: [RecordValue] {
        rows.values.filter { $0["kind"] == "setPlans" }.map { $0["data"] }.sorted { $0.id < $1.id }
    }

    func send(_ request: Data, in space: ShownSpace, set: RecordSet) async throws -> Data {
        let body = try RecordValue(json: request)
        if body["table"] == "records" {
            let after = try XCTUnwrap(body["after"].int), limit = try XCTUnwrap(body["limit"].int)
            let next = rows.values.filter { $0["rev"].int! > after }.sorted { $0["rev"].int! < $1["rev"].int! }
            return try RecordValue.array(Array(next.prefix(limit))).jsonData()
        }
        var answers = [RecordValue]()
        for sent in try XCTUnwrap(body["rows"].elements) {
            let key = RecordValue.array([sent["kind"], sent["id"]])
            let old = rows[key]?["data"]
            var data = limited(sent["data"], replacing: old)
            if let old {
                let (newer, older) = try wins(old, data) ? (old, data) : (data, old)
                let kind = sent["kind"].text.flatMap(RecordKind.init(rawValue:))
                data = merges ? GoalMerge.versions(kind, base: newer, other: older) : newer
            }
            if data != old {
                head += 1
                rows[key] = ["kind": sent["kind"], "id": sent["id"], "data": data,
                             "updated_at": data["updatedAt"], "rev": .integer(head)]
            }
            if data != sent["data"], let stored = rows[key] { answers.append(stored) }
        }
        return try RecordValue.array(answers).jsonData()
    }

    // SQL orders two rows with the same time by a hash. Any fixed order does here.
    private func wins(_ a: RecordValue, _ b: RecordValue) throws -> Bool {
        let one = a["updatedAt"].number!, two = b["updatedAt"].number!
        guard one == two else { return one > two }
        return try String(decoding: a.jsonData(), as: UTF8.self) > String(decoding: b.jsonData(), as: UTF8.self)
    }

    // A time more than an hour ahead gives way to the server's.
    private func limited(_ data: RecordValue, replacing old: RecordValue?) -> RecordValue {
        guard var fields = data.fields else { return data }
        let limit = Double(now + 3_600_000)
        if data["updatedAt"].number! > limit { fields["updatedAt"] = .integer(now) }
        if merges, GoalMerge.time(data) > limit {
            fields["overrideAt"] = .numeric(max(Double(now), GoalMerge.time(old ?? .null) + 1))
        }
        return .object(fields)
    }
}

private struct RandomIDs: IDSource {
    func nextID() -> String { UUID().uuidString }
}

private extension StoreCommand {
    func storedPlans() throws -> [RecordValue] {
        try db.rows("SELECT payload FROM records WHERE owner = ? AND space = ? AND kind = 'setPlans'", space.bindings) {
            try RecordValue(json: $0.blob(0))
        }.sorted { $0.id < $1.id }
    }

    /// Rows still to go up, and programs whose goals are still to be worked out.
    func unsettled() throws -> Int64 {
        try db.integer("SELECT count(pending) FROM records WHERE owner = ? AND space = ?", space.bindings)
            + db.integer("SELECT count(*) FROM sync_regeneration")
    }
}

/// Phones that share a program: five weeks with three sets of one exercise.
private struct GoalPhones {
    let server: GoalTimeServer
    var names: [String]
    var stores = [String: WorkoutStore]()
    /// How far off each phone's clock is.
    var skew = [String: Int64]()
    var time: Int64 = 1_735_689_600_000

    static func slot(_ week: Int, _ set: Int = 1) -> RecordKey { SlotID.plan("e", week: week, set: set) }
    /// The space as the account lists it.
    static let shown: RecordValue = ["id": .string(home.id), "name": "My programs", "role": "trainer", "personal": true]
    static func goal(_ weight: Double, future: Bool = false) -> RecordValue {
        ["weight": .numeric(weight), "reps": 5, "propagate": .bool(future)]
    }

    init(_ server: GoalTimeServer, _ names: [String]) {
        self.server = server
        self.names = names
    }

    private mutating func tick(_ phone: String) async -> TrainingWrite {
        time += 1_000
        await server.tick(time)
        return TrainingWrite(at: time + (skew[phone] ?? 0), ids: RandomIDs())
    }

    @discardableResult
    mutating func on<T: Sendable>(
        _ phone: String, _ body: @Sendable (borrowing StoreCommand, TrainingWrite) throws -> T
    ) async throws -> T {
        let write = await tick(phone)
        let store = try XCTUnwrap(stores[phone])
        return try await store.command(in: home) { tx in try body(tx, write) }
    }

    mutating func sync(_ phone: String) async throws {
        let write = await tick(phone)
        let store = try XCTUnwrap(stores[phone])
        try await Replicator(store: store, transport: server).syncSpace(in: home) { write }
    }

    mutating func set(_ phone: String, week: Int, _ weight: Double, future: Bool = false) async throws {
        try await on(phone) { tx, write in
            try tx.setGoal(program: "p", plan: Self.slot(week), weight: weight, reps: 5, future: future, write)
        }
    }

    mutating func clear(_ phone: String, week: Int) async throws {
        try await on(phone) { tx, write in
            try tx.clearGoal(program: "p", plan: Self.slot(week), metric: .weighted, write)
        }
    }

    mutating func log(_ phone: String, _ plan: RecordKey, _ weight: Double, _ reps: Int) async throws {
        try await on(phone) { tx, write in
            try tx.logOutsideWorkout(program: "p", plan: plan, weight: weight, reps: reps, write)
        }
    }

    /// Log all of week 1, well enough to move the next goals up from 45 to 50.
    mutating func log(_ phone: String) async throws {
        for number in 1...3 { try await log(phone, Self.slot(1, number), 45, 12) }
    }

    mutating func backup(_ phone: String) async throws -> Data {
        try await on(phone) { tx, write in try tx.phoneBackup(as: Self.shown, at: write.at) }
    }

    /// Restores a file while signed in and returns how many records went in.
    @discardableResult
    mutating func restore(_ phone: String, _ data: Data) async throws -> Int {
        let preview = try await on(phone) { tx, write in
            try tx.previewRestore(BackupFile(data, now: write.at), includeAccount: true, shown: Self.shown)
        }
        return try await on(phone) { tx, write in try tx.confirmRestore(preview, write).merged }
    }

    mutating func plan(_ phone: String, week: Int) async throws -> RecordValue {
        try await on(phone) { tx, _ in try payload(tx, .setPlans, Self.slot(week)) }
    }

    /// Every phone syncs in turn until nobody has anything new. Then they all
    /// hold what the server does, with goals to match.
    @discardableResult
    mutating func everyone(line: UInt = #line) async throws -> [RecordKey: RecordValue] {
        var last = [RecordValue](), passes = 0
        while true {
            for name in names { try await sync(name) }
            let plans = await server.plans
            if plans == last { break }
            last = plans
            passes += 1
            if passes == 6 {
                XCTFail("phones keep changing each other", line: line)
                throw Interrupted.unexpectedRequest
            }
        }
        for name in names {
            let (held, left) = try await on(name) { tx, write in
                let held = try tx.storedPlans()
                try tx.regenerate("p", write)
                return (held, try tx.unsettled())
            }
            XCTAssertEqual(held, last, name, line: line)
            XCTAssertEqual(left, 0, "\(name) had goals to work out again", line: line)
        }
        return Dictionary(uniqueKeysWithValues: last.map { ($0.id, $0) })
    }
}

extension WorkoutStoreTests {
    private func goalPhones(merges: Bool, _ names: [String] = ["gym", "home"]) async throws -> GoalPhones {
        var phones = GoalPhones(GoalTimeServer(merges: merges), names)
        for name in names {
            phones.stores[name] = try WorkoutStore(url: temporaryStoreURL(), initialSpace: home)
            try await phones.sync(name)
        }
        var program = try XCTUnwrap(block("p").fields), lift = try XCTUnwrap(exercise.fields)
        program["weeks"] = 5
        lift["defaultSets"] = 3
        lift["startWeight"] = 45
        lift["progression"] = ["type": "double_progression", "unit": "lb", "increment": 5]
        try await phones.on(names[0]) { [program, lift] tx, write in
            try tx.write(.programs, .object(program))
            try tx.write(.days, day("d", "p"))
            try tx.write(.exercises, .object(lift))
            try tx.regenerate("p", write)
        }
        try await phones.everyone()
        return phones
    }

    func testGoalTimesKeepAGoalThroughAWeekLoggedOnAnotherPhone() async throws {
        for merges in [true, false] {
            for order in [["gym", "home"], ["home", "gym"]] {
                var phones = try await goalPhones(merges: merges)
                try await phones.set("home", week: 2, 80)
                try await phones.log("gym")
                // The phone at the gym worked its goals out later, so its row is the newer one.
                let mine = try await phones.plan("gym", week: 2), theirs = try await phones.plan("home", week: 2)
                XCTAssertGreaterThan(try XCTUnwrap(mine["updatedAt"].number), try XCTUnwrap(theirs["updatedAt"].number))
                for name in order { try await phones.sync(name) }
                let stored = try await phones.everyone()[GoalPhones.slot(2)]
                XCTAssertEqual(stored?["override"], GoalPhones.goal(80))
                XCTAssertEqual(stored?["goalWeight"], 50)
                XCTAssertEqual(stored?["overrideAt"], theirs["overrideAt"])
            }
        }
    }

    func testGoalTimesKeepAClearedGoalCleared() async throws {
        for merges in [true, false] {
            var phones = try await goalPhones(merges: merges)
            try await phones.set("home", week: 2, 80)
            try await phones.everyone()
            try await phones.clear("home", week: 2)
            try await phones.log("gym")
            let mine = try await phones.plan("gym", week: 2)
            XCTAssertEqual(mine["override"], GoalPhones.goal(80))
            for name in ["home", "gym"] { try await phones.sync(name) }
            let settled = try await phones.everyone()
            let stored = try XCTUnwrap(settled[GoalPhones.slot(2)])
            XCTAssertFalse(stored.has("override"))
            XCTAssertEqual(stored["goalWeight"], 50)
        }
    }

    func testGoalTimesWorkOutTheWeeksAfterAGoalFromAnotherPhone() async throws {
        for merges in [true, false] {
            var phones = try await goalPhones(merges: merges)
            try await phones.set("home", week: 3, 70, future: true)
            // Week 5 follows week 2 here, in a newer row: this phone doesn't know about week 3.
            try await phones.set("gym", week: 2, 80, future: true)
            let fifth = try await phones.plan("gym", week: 5)
            XCTAssertEqual(Goals.effective(fifth)["weight"], 80)
            for name in ["gym", "home"] { try await phones.sync(name) }
            try await phones.everyone()
            for name in phones.names {
                var weights = [RecordValue]()
                for week in 2...5 { weights.append(Goals.effective(try await phones.plan(name, week: week))["weight"]) }
                XCTAssertEqual(weights, [80, 70, 70, 70], name)
            }
        }
    }

    func testGoalTimesKeepTheLaterOfTwoGoals() async throws {
        for merges in [true, false] {
            var phones = try await goalPhones(merges: merges)
            try await phones.set("home", week: 3, 80)
            try await phones.set("gym", week: 3, 70)
            try await phones.log("home")
            for name in ["gym", "home"] { try await phones.sync(name) }
            let stored = try await phones.everyone()[GoalPhones.slot(3)]
            XCTAssertEqual(stored?["override"], GoalPhones.goal(70))
            XCTAssertEqual(stored?["goalWeight"], 50)
        }
    }

    func testGoalTimesLetASlowClockReplaceAGoalItHasSeen() async throws {
        for merges in [true, false] {
            var phones = try await goalPhones(merges: merges)
            phones.skew = ["home": 1_800_000, "gym": -1_800_000]
            try await phones.set("home", week: 3, 80)
            try await phones.everyone()
            try await phones.set("gym", week: 3, 70)
            try await phones.log("home")
            let stored = try await phones.everyone()[GoalPhones.slot(3)]
            XCTAssertEqual(stored?["override"], GoalPhones.goal(70))
            XCTAssertEqual(stored?["goalWeight"], 50)
            try await phones.clear("gym", week: 3)
            try await phones.everyone()
            let cleared = try await phones.plan("home", week: 3)
            XCTAssertFalse(cleared.has("override"))
        }
    }

    func testGoalTimesFromAClockHoursAheadGiveWayToTheNextGoal() async throws {
        for merges in [true, false] {
            var phones = try await goalPhones(merges: merges)
            phones.skew = ["home": 7_200_000]
            try await phones.set("home", week: 3, 80)
            let settled = try await phones.everyone()
            let first = try XCTUnwrap(settled[GoalPhones.slot(3)])
            XCTAssertEqual(first["override"], GoalPhones.goal(80))
            if merges { XCTAssertLessThanOrEqual(GoalMerge.time(first), Double(phones.time)) }
            try await phones.set("gym", week: 3, 70)
            let next = try await phones.everyone()[GoalPhones.slot(3)]
            XCTAssertEqual(next?["override"], GoalPhones.goal(70))
        }
    }

    /// A restore and a logged week make this phone's rows the newest of all.
    /// The goal chosen last stays anyway, in the file or on another phone (#109).
    func testGoalTimesRestoreWhileSignedInKeepsTheGoalChosenLast() async throws {
        for merges in [true, false] {
            // Another phone's goal only reaches this one after the restore, or is here already.
            for (fileIsLater, here) in [(false, false), (false, true), (true, false)] {
                var phones = try await goalPhones(merges: merges, ["gym", "home", "tablet"])
                if fileIsLater { try await phones.set("gym", week: 3, 80) }
                try await phones.set("home", week: 3, 60)
                let file = try await phones.backup("home")
                // Only the file is left of that phone.
                phones.names = ["gym", "tablet"]
                if !fileIsLater { try await phones.set("gym", week: 3, 80) }
                try await phones.sync("gym")
                if here { try await phones.sync("tablet") }
                let merged = try await phones.restore("tablet", file)
                XCTAssertEqual(merged, here ? 0 : 1)
                try await phones.log("tablet")
                try await phones.sync("tablet")
                let stored = try await phones.everyone()[GoalPhones.slot(3)]
                XCTAssertEqual(stored?["override"], GoalPhones.goal(fileIsLater ? 60 : 80))
                XCTAssertEqual(stored?["goalWeight"], 50)
            }
        }
    }

    /// Signed out, the second file asks which goals to keep in a week trained
    /// here. Signed in, its later goal goes in, as on web. testRestoredGoalManifest
    /// compares every record with web's.
    func testGoalTimesTakeALaterGoalFromASecondBackupWhileSignedIn() async throws {
        for merges in [true, false] {
            var phones = try await goalPhones(merges: merges)
            try await phones.set("home", week: 3, 60)
            let first = try await phones.backup("home")
            try await phones.set("home", week: 3, 80)
            try await phones.log("home", GoalPhones.slot(3, 2), 45, 5)
            let second = try await phones.backup("home")
            phones.names = ["gym"]
            try await phones.restore("gym", first)
            try await phones.log("gym")
            try await phones.log("gym", GoalPhones.slot(3, 3), 50, 5)
            try await phones.restore("gym", second)
            let held = try await phones.plan("gym", week: 3)
            XCTAssertEqual(held["override"], GoalPhones.goal(80))
            XCTAssertEqual(held["goalWeight"], 50)
            let notes = try await phones.on("gym") { tx, _ in try tx.savedGoals().count }
            XCTAssertEqual(notes, 0, "those are for a phone that signs in later")
            let stored = try await phones.everyone()[GoalPhones.slot(3)]
            XCTAssertEqual(stored?["override"], GoalPhones.goal(80))
        }
    }

    func testGoalTimesLetAnOlderAppChangeAGoal() async throws {
        for merges in [true, false] {
            var phones = try await goalPhones(merges: merges)
            // That app writes only the fields it knows, so the time it found stays.
            func change(_ goal: RecordValue?) async throws {
                try await phones.on("gym") { tx, write in
                    try tx.revise(.setPlans, payload(tx, .setPlans, GoalPhones.slot(3)), write) { $0["override"] = goal }
                }
            }
            try await phones.set("home", week: 3, 80)
            try await phones.everyone()
            try await change(GoalPhones.goal(90))
            try await phones.sync("gym")
            // A database that merges gives the change a time, so a phone that
            // hasn't seen it can't undo it by logging. An older one can't tell
            // which of the two changed, and the newer row wins, as it used to.
            if merges { try await phones.log("home") }
            let stored = try await phones.everyone()[GoalPhones.slot(3)]
            XCTAssertEqual(stored?["override"], GoalPhones.goal(90))
            try await change(nil)
            try await phones.everyone()
            for name in phones.names {
                let cleared = try await phones.plan(name, week: 3)
                XCTAssertFalse(cleared.has("override"), name)
            }
        }
    }

    /// What a phone that updates from the last version has: goals without a time.
    func testGoalTimesReplaceAGoalFromBeforeGoalsHadOne() async throws {
        for merges in [true, false] {
            var phones = try await goalPhones(merges: merges)
            try await phones.on("home") { tx, write in
                for week in [2, 3] {
                    try tx.revise(.setPlans, payload(tx, .setPlans, GoalPhones.slot(week)), write) {
                        $0["override"] = GoalPhones.goal(80)
                    }
                }
            }
            try await phones.everyone()
            try await phones.clear("home", week: 3)
            // Working goals out leaves the other one alone, still without a time.
            try await phones.log("gym")
            let stored = try await phones.everyone()
            let kept = try XCTUnwrap(stored[GoalPhones.slot(2)]), cleared = try XCTUnwrap(stored[GoalPhones.slot(3)])
            XCTAssertEqual(kept["override"], GoalPhones.goal(80))
            XCTAssertFalse(kept.has("overrideAt"))
            XCTAssertFalse(cleared.has("override"))
            XCTAssertEqual([kept["goalWeight"], cleared["goalWeight"]], [50, 50])
        }
    }

    /// For a longer run: GOAL_SEEDS=200.
    func testGoalTimesKeepEveryLastChoiceOnThreePhonesInAnyOrder() async throws {
        let runs = ProcessInfo.processInfo.environment["GOAL_SEEDS"].flatMap(Int.init) ?? 3
        for merges in [true, false] {
            for seed in 1...runs {
                var phones = try await goalPhones(merges: merges, ["gym", "home", "tablet"])
                phones.skew = ["home": -600_001, "tablet": 1_800_003]
                var state = UInt64(seed) &* 7919
                func pick(_ n: Int) -> Int {
                    state = (state &* 1_103_515_245 &+ 12_345) % 2_147_483_648
                    return Int(state >> 8) % n
                }
                // The last choice for each set. Two, if both phones replaced
                // the same goal dated ahead: then either may stay.
                var chosen = [RecordKey: (at: Double, goals: [RecordValue])]()
                var files = [Data]()
                for _ in 0..<24 {
                    let phone = phones.names[pick(3)], plan = GoalPhones.slot(1 + pick(5), 1 + pick(3))
                    let action = pick(8), weight = Double(40 + 5 * pick(12)), future = pick(2) == 1
                    switch action {
                    case 0, 1, 2:
                        // Cleared a third of the time.
                        let (was, now) = try await phones.on(phone) { tx, write in
                            let was = try tx.storedPlans()
                            try tx.setGoalOverride(program: "p", plan: plan,
                                                   values: action == 2 ? nil : ["weight": .numeric(weight), "reps": 5],
                                                   future: action != 2 && future, allowLogged: true, write)
                            return (was, try tx.storedPlans())
                        }
                        XCTAssertEqual(was.map(\.id), now.map(\.id))
                        for (old, new) in zip(was, now) {
                            let at = GoalMerge.time(new)
                            guard at != GoalMerge.time(old) else {
                                XCTAssertTrue(GoalMerge.sameGoal(old, new), "a goal changed without a time")
                                continue
                            }
                            XCTAssertGreaterThan(at, GoalMerge.time(old))
                            if let last = chosen[new.id], last.at >= at {
                                if last.at == at { chosen[new.id]?.goals.append(new) }
                            } else {
                                chosen[new.id] = (at, [new])
                            }
                        }
                    case 3:
                        try await phones.on(phone) { tx, write in
                            let progress = try tx.trainingProgram("p").progress
                            let done = Set(progress.logs.map { $0["setPlanId"] })
                            if let next = progress.plans.sorted(by: { $0.id < $1.id }).first(where: { !done.contains($0["id"]) }) {
                                try tx.logOutsideWorkout(program: "p", plan: next.id, weight: weight, reps: 12, write)
                            }
                        }
                    case 4: files.append(try await phones.backup(phone))
                    case 5: if !files.isEmpty { try await phones.restore(phone, files[pick(files.count)]) }
                    default: try await phones.sync(phone)
                    }
                }
                let stored = try await phones.everyone()
                XCTAssertFalse(chosen.isEmpty)
                for (id, last) in chosen {
                    let plan = try XCTUnwrap(stored[id])
                    XCTAssertTrue(last.goals.contains { GoalMerge.sameGoal($0, plan) },
                                  "run \(seed), merges \(merges): \(id) ends with \(plan["override"])")
                    if merges { XCTAssertGreaterThanOrEqual(GoalMerge.time(plan), last.at) }
                }
            }
        }
    }

    /// Merged, a refused plan would only be refused again. The newer row stays whole.
    func testGoalTimesLeaveARefusedPlanAsItIs() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: home)
        func plan(_ weight: Double, at: Int64) throws -> RecordValue {
            var fields = try XCTUnwrap(manual.fields)
            fields["override"] = GoalPhones.goal(weight)
            fields["overrideAt"] = .integer(at)
            fields["updatedAt"] = 5_000
            return .object(fields)
        }
        let refused = try plan(80, at: 3_000)
        var older = try XCTUnwrap(plan(70, at: 4_000).fields), newer = try XCTUnwrap(plan(60, at: 2_000).fields)
        older["updatedAt"] = 4_000
        newer["updatedAt"] = 6_000
        try await store.command(in: home) { [older, newer] tx in
            try tx.write(.setPlans, refused)
            let pending = try XCTUnwrap(tx.record(.setPlans, key: manual.id)?.pending)
            try tx.settle(.setPlans, key: manual.id, pending: pending, refused: "not allowed for this role")
            XCTAssertNil(try PullPage.merge(tx, .setPlans, .object(older)))
            XCTAssertEqual(try payload(tx, .setPlans, manual.id), refused)
            XCTAssertNotNil(try tx.record(.setPlans, key: manual.id)?.refused)
            XCTAssertEqual(try PullPage.merge(tx, .setPlans, .object(newer)), .object(newer))
            let row = try XCTUnwrap(tx.record(.setPlans, key: manual.id))
            XCTAssertNil(row.pending)
            XCTAssertNil(row.refused)
        }
    }

    func testGoalTimesRestoreKeepsTheGoalSetLast() async throws {
        @Sendable func plan(_ number: Int64, goal: Double?, at: Int64?, updated: Int64) -> RecordValue {
            var fields: RecordValue.Fields = [
                "id": .string("e:w1:s\(number)"), "programId": "p", "exerciseId": "e", "week": 1, "setNumber": .integer(number),
                "goalWeight": 20, "goalReps": 12, "createdAt": 1, "updatedAt": .integer(updated),
            ]
            fields["override"] = goal.map { GoalPhones.goal($0) }
            fields["overrideAt"] = at.map(RecordValue.integer)
            return .object(fields)
        }
        let store = try WorkoutStore(url: temporaryStoreURL())
        // Our later goal is in an older row, and we worked the other set's goals out since.
        try await store.command(in: .local) { tx in
            try tx.write(.programs, block("p"))
            try tx.write(.days, day("d", "p"))
            try tx.write(.exercises, exercise)
            try tx.write(.setPlans, plan(1, goal: 70, at: 3_000, updated: 3_000))
            try tx.write(.setPlans, plan(2, goal: nil, at: nil, updated: 9_000))
        }
        let file = try BackupRules.phoneSnapshot([
            .programs: [block("p")], .days: [day("d", "p")], .exercises: [exercise],
            .setPlans: [plan(1, goal: 60, at: 2_000, updated: 9_000), plan(2, goal: 80, at: 4_000, updated: 4_000)],
        ], at: 9_000).jsonData()
        let preview = try await store.previewPhoneRestore(file, in: .local, includeAccount: false, now: 10_000)
        XCTAssertEqual(preview.changes, 2)
        XCTAssertEqual(preview.spaceCounts["updated"], 2)
        _ = try await store.confirmPhoneRestore(preview, stamp("unused", 10_000))
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.storedPlans(), [plan(1, goal: 70, at: 3_000, updated: 9_001),
                                                  plan(2, goal: 80, at: 4_000, updated: 9_001)])
        }
        let again = try await store.previewPhoneRestore(file, in: .local, includeAccount: false, now: 10_000)
        XCTAssertEqual(again.changes, 0)
    }
}

extension WorkoutStoreTests {
    /// The cases the database and the web app are tested with too, in both orders.
    func testGoalMergeCases() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "goal-merge", withExtension: "json"))
        let file = try JSON(json: Data(contentsOf: url))
        let plan = try XCTUnwrap(file["plan"].fields)
        let cases = try XCTUnwrap(file["cases"].elements)
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let name = item["name"].text ?? ""
            func full(_ row: JSON) throws -> JSON {
                let whole = JSON.object(plan.merging(try XCTUnwrap(row.fields)) { _, own in own })
                XCTAssertTrue(RecordKind.setPlans.isValid(whole), name)
                return whole
            }
            let versions = try XCTUnwrap(item["versions"].elements).map(full)
                .sorted { ($0["updatedAt"].number ?? 0) < ($1["updatedAt"].number ?? 0) }
            XCTAssertEqual(versions.count, 2, name)
            let merged = try full(item["merged"])
            XCTAssertEqual(GoalMerge.merge(versions[1], versions[0]), merged, name)
            // Merging what came out with either again changes nothing.
            for version in versions { XCTAssertEqual(GoalMerge.merge(merged, version), merged, name) }
        }
    }

    /// Which goal a program copy keeps of several for one set. The web app runs the same cases.
    func testCopiedGoalCases() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "copied-goals", withExtension: "json"))
        let file = try JSON(json: Data(contentsOf: url))
        let plan = try XCTUnwrap(file["plan"].fields)
        let cases = try XCTUnwrap(file["cases"].elements)
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let name = item["name"].text ?? ""
            let plans = try XCTUnwrap(item["versions"].elements).map { row in
                JSON.object(plan.merging(try XCTUnwrap(row.fields)) { _, own in own })
            }
            XCTAssertTrue(plans.allSatisfy(RecordKind.setPlans.isValid), name)
            for order in [plans, plans.reversed()] {
                XCTAssertEqual(GoalMerge.choicePerSet(order).map(\.id), item["kept"].key.map { [$0] } ?? [], name)
            }
        }
    }

    private func dated(_ weight: Double?, at: Int64? = nil, updated: Int64 = 1_000, base: Int64 = 20) -> JSON {
        var fields = manual.fields ?? [:]
        fields["override"] = weight.map { GoalPhones.goal($0) }
        fields["overrideAt"] = at.map(JSON.integer)
        fields["goalWeight"] = .integer(base)
        fields["updatedAt"] = .integer(updated)
        return .object(fields)
    }

    func testGoalMergeTimeOfAChoice() {
        XCTAssertEqual(GoalMerge.time(["overrideAt": "soon"]), 0)
        XCTAssertEqual(GoalMerge.time(dated(80)), 0)
        // Now, or just after the choice it replaces when this clock is behind.
        XCTAssertEqual(GoalMerge.chosen(at: 5_000, over: dated(80)), 5_000)
        XCTAssertEqual(GoalMerge.chosen(at: 5_000, over: dated(80, at: 4_000)), 5_000)
        XCTAssertEqual(GoalMerge.chosen(at: 5_000, over: dated(80, at: 9_000)), 9_001)
        XCTAssertEqual(GoalMerge.chosen(at: 5_000, over: dated(80, at: 9_000), dated(nil, at: 9_500)), 9_501)
    }

    func testGoalMergeComparesGoalsByWhatTheyAskFor() {
        func goal(_ values: JSON) -> JSON { ["override": values] }
        XCTAssertTrue(GoalMerge.sameGoal([:], goal(.null)))
        XCTAssertTrue(GoalMerge.sameGoal(goal(["weight": 80, "propagate": false]),
                                         goal(["propagate": false, "weight": .fraction(80)])))
        XCTAssertFalse(GoalMerge.sameGoal(goal(["weight": 80, "propagate": false]), goal(["weight": 80, "propagate": true])))
        XCTAssertFalse(GoalMerge.sameGoal(goal(["weight": 80, "propagate": false]), [:]))
    }

    func testGoalMergePickIsAChoiceOnlyIfTheGoalsDiffer() {
        let here = dated(60, at: 700, updated: 6_000), there = dated(80, at: 900, updated: 9_000)
        XCTAssertEqual(GoalMerge.pick(here, over: there, at: 5_000), dated(60, at: 5_000, updated: 9_001))
        XCTAssertEqual(GoalMerge.pick(there, over: here, at: 12_000), dated(80, at: 12_000, updated: 12_000))
        // Only the goals the app worked out differ: nobody chose a goal.
        XCTAssertEqual(GoalMerge.pick(dated(nil, updated: 6_000, base: 50), over: dated(nil, updated: 9_000, base: 45), at: 12_000),
                       dated(nil, updated: 12_000, base: 50))
        XCTAssertEqual(GoalMerge.pick(dated(80, updated: 6_000, base: 50), over: dated(80, at: 900, base: 45), at: 12_000),
                       dated(80, at: 900, updated: 12_000, base: 50))
    }

    func testGoalMergeAnswerPutsBackAGoalAnOlderDatabaseDropped() {
        let sent = dated(80, at: 4_000, updated: 4_000), newer = dated(nil, updated: 5_000, base: 50)
        XCTAssertEqual(GoalMerge.answer(.setPlans, newer, sent: sent), dated(80, at: 4_000, updated: 5_001, base: 50))
        // So does clearing one: without its time, an earlier goal from another phone would come back.
        XCTAssertEqual(GoalMerge.answer(.setPlans, newer, sent: dated(nil, at: 4_000, updated: 4_000)),
                       dated(nil, at: 4_000, updated: 5_001, base: 50))
        // Final: our clock is far ahead and the answer has the goal with the server's time.
        let limited = dated(80, at: 5_000, updated: 5_000)
        XCTAssertEqual(GoalMerge.answer(.setPlans, limited, sent: dated(80, at: 9_000_000, updated: 9_000_000)), limited)
        // Final: a later goal, and every other kind.
        let later = dated(90, at: 4_500, updated: 5_000)
        XCTAssertEqual(GoalMerge.answer(.setPlans, later, sent: sent), later)
        XCTAssertEqual(GoalMerge.answer(.setLogs, newer, sent: sent), newer)
    }
}
