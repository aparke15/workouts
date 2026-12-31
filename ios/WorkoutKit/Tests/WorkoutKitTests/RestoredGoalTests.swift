import XCTest
import os
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

private typealias JSON = RecordValue
private enum ReplayFailure: Error { case invalid, divergentTie, mismatch }

private func readGoalFixture(_ path: String) throws -> JSON {
    let url = try XCTUnwrap(Bundle.module.resourceURL).appending(path: "restored-goals/\(path).json")
    return try JSON(json: Data(contentsOf: url))
}

private final class Draws: IDSource {
    let remaining: OSAllocatedUnfairLock<[String]>
    init(_ values: [JSON]) throws {
        remaining = OSAllocatedUnfairLock(initialState: try values.reversed().map { try XCTUnwrap($0.text) })
    }
    func nextID() -> String {
        guard let id = remaining.withLock({ $0.popLast() }) else { XCTFail("unexpected draw"); return "" }
        return id
    }
}

// Owner-only model of push_records, merging set plans as it does. The
// sequence advances on every attempted insert, even if the existing winner
// is returned. No case needs SQL's JSONB hash ordering for a divergent
// equal-time choice.
private actor RestoredGoalServer: SyncTransport {
    let space: ShownSpace
    var rows: [JSON: JSON] = [:]
    var head = 0
    var cap = 1_000
    private var waiting: AsyncStream<Void>.Continuation?
    private var release: CheckedContinuation<Void, Never>?
    private(set) var pushes = 0

    init(_ incoming: [JSON], _ space: ShownSpace) throws {
        self.space = space
        for row in incoming {
            let revision = try XCTUnwrap(row["rev"].int)
            let key = JSON.array([row["kind"], row["id"]])
            guard rows[key] == nil, revision > head else { throw ReplayFailure.invalid }
            rows[key] = row
            head = revision
        }
    }

    func holdEmpty(pageSize: Int, signal: AsyncStream<Void>.Continuation) {
        cap = pageSize
        waiting = signal
    }

    func resume() {
        release?.resume()
        release = nil
    }

    func send(_ request: Data, in destination: ShownSpace, set: RecordSet) async throws -> Data {
        let body = try JSON(json: request)
        let peer = ShownSpace(owner: space.owner, id: space.id)
        guard set == .space, destination == space || (destination == peer && body["table"] == "records")
        else { throw ReplayFailure.invalid }
        if body["table"] == "records" {
            let after = try XCTUnwrap(body["after"].int)
            let limit = min(cap, try XCTUnwrap(body["limit"].int))
            XCTAssertEqual(body["kinds"], .strings(RecordSet.space.kinds.map(\.rawValue)))
            let result = rows.values.filter { $0["rev"].int! > after }.sorted { $0["rev"].int! < $1["rev"].int! }
            if result.isEmpty, let waiting {
                await withCheckedContinuation { continuation in
                    release = continuation
                    self.waiting = nil
                    waiting.yield()
                }
            }
            return try JSON.array(Array(result.prefix(limit))).jsonData()
        }
        guard waiting == nil, release == nil, body["rpc"] == "push_records", let batch = body["rows"].elements, !batch.isEmpty
        else { throw ReplayFailure.invalid }
        pushes += 1
        var winners = [JSON]()
        for sent in batch {
            let key = JSON.array([sent["kind"], sent["id"]])
            var data = sent["data"]
            XCTAssertEqual(sent["id"], data["id"])
            XCTAssertEqual(sent["updated_at"], data["updatedAt"])
            XCTAssertFalse(data.has("dirty"))
            head += 1
            if let old = rows[key] {
                if old["data"] == data { continue }
                if old["updated_at"] == sent["updated_at"] { throw ReplayFailure.divergentTie }
                let theirs = old["updated_at"].number! > sent["updated_at"].number!
                data = GoalMerge.versions(sent["kind"].text.flatMap(RecordKind.init(rawValue:)),
                                          base: theirs ? old["data"] : data, other: theirs ? data : old["data"])
                if data == old["data"] {
                    winners.append(old)
                    continue
                }
            }
            var fields = try XCTUnwrap(sent.fields)
            fields["data"] = data
            fields["updated_at"] = data["updatedAt"]
            fields["rev"] = .integer(Int64(head))
            rows[key] = .object(fields)
            if data != sent["data"] { winners.append(.object(fields)) }
        }
        return try JSON.array(winners).jsonData()
    }
}

private extension StoreCommand {
    // Test-only discovery boundary. Only this empty synthetic destination
    // can adopt anonymous rows. No shipped sign-in or lifecycle bypass.
    func discover(_ destination: ShownSpace, generation: UUID) throws {
        guard space == .local, try db.integer("SELECT count(*) FROM records WHERE owner <> 'anonymous'") == 0
        else { throw ReplayFailure.invalid }
        let move = destination.bindings + space.bindings
        try db.execute("UPDATE records SET owner = ?, space = ? WHERE owner = ? AND space = ?", move)
        try db.execute("UPDATE restored_goals SET owner = ?, space = ? WHERE owner = ? AND space = ?", move)
        try db.execute("UPDATE shown_space SET owner = ?, space = ?, generation = ?",
                       destination.bindings + [.integer(destination.generation)])
        let writer = StoreCommand(db: db, space: destination, version: version, loading: nil, receiving: nil)
        let marker = FirstLoad(id: generation, staged: true)
        try writer.setLoadingMarker(JSONEncoder().encode(marker))
    }

    func goalState() throws -> JSON {
        func list(_ kind: RecordKind) throws -> [JSON] {
            try db.rows("SELECT payload, pending FROM records WHERE owner = ? AND space = ? AND kind = ?",
                        space.bindings + [.text(kind.rawValue)]) { row -> JSON in
                var fields = try XCTUnwrap(JSON(json: row.blob(0)).fields)
                if row.optionalInteger(1) != nil { fields["dirty"] = 1 }
                return .object(fields)
            }.sorted { $0.id < $1.id }
        }
        let programs = try list(.programs)
        let staged = try db.rows("""
            SELECT kind, payload, revision FROM staged WHERE owner = ? AND space = ? ORDER BY kind, id
            """, space.bindings) { row -> JSON in
                let data = try JSON(json: row.blob(1))
                return ["kind": .string(try XCTUnwrap(row.text(0))), "id": data["id"], "data": data,
                        "updated_at": data["updatedAt"], "rev": .integer(row.integer(2))]
            }
        let markers: [JSON] = try savedGoals().sorted { $0.key < $1.key }.map { id, value in
            ["key": .string("restore.goal:" + (try id.requireString())), "value": value]
        }
        let pending = try db.integer("SELECT count(pending) FROM records WHERE owner = ? AND space = ?", space.bindings)
        let saved = try self.cursor(.space)
        let cursor: JSON = saved.map {
            ["rev": .integer($0.revision), "kinds": .strings($0.knownKinds.map(\.rawValue))]
        } ?? .null
        let status: JSON = loading.map {
            ["space": .string(space.id), "local": .array(programs.map { $0["id"] }),
             "arrived": .array($0.arrived.map { RecordKey(utf16: $0) }.sorted().map(JSON.stringUnits))]
        } ?? .null
        return try ["cursor": cursor, "loading": status, "pending": .integer(pending),
                    "markers": .array(markers), "staged": .array(staged), "programs": .array(programs),
                    "exercises": .array(list(.exercises)), "plans": .array(list(.setPlans)), "logs": .array(list(.setLogs))]
    }

    func edit(_ op: String, _ args: [JSON], _ write: TrainingWrite) throws {
        let id = try XCTUnwrap(args.first?.key)
        let kind: RecordKind = op == "quickSwap" ? .exercises : .setPlans
        let stored = try XCTUnwrap(record(kind, key: id))
        let row = try JSON(json: Data(stored.payload.utf8))
        let program = try XCTUnwrap(row["programId"].key)
        switch op {
        case "logSet":
            try logOutsideWorkout(program: program, plan: id, weight: XCTUnwrap(args[1]["weight"].number),
                                  reps: XCTUnwrap(args[1]["reps"].int), write)
        case "clearGoalOverride", "setGoalOverride":
            let clear = op == "clearGoalOverride"
            try setGoalOverride(program: program, plan: id, values: clear ? nil : XCTUnwrap(args[1].fields),
                                future: !clear && args[2] == "future", allowLogged: true, write)
        case "quickSwap":
            // Exercise the real session command without creating program
            // state or workout history absent from this web operation.
            let session = try WorkoutSession(programId: program.requireString(), dayId: XCTUnwrap(row["dayId"].text),
                                             week: XCTUnwrap(args[1].int), startedAt: write.at)
            try setActiveSession(JSONEncoder().encode(session))
            try quickSwap(WorkoutTarget(space: space, revision: nil), exercise: id,
                          name: XCTUnwrap(args[2].text), startWeight: args[3].number, write)
            try setActiveSession(nil)
        default: throw ReplayFailure.invalid
        }
    }
}

// This driver has no access to expected observations or manifest counts.
private struct GoalReplay {
    let url: URL
    let destination: ShownSpace
    let server: RestoredGoalServer
    let backups, incoming: [JSON]
    var store: WorkoutStore
    var space = ShownSpace.local
    var discovering = false
    var preview: PhoneRestorePreview?
    var observations = [(String, JSON)]()
    var suspended: Task<Void, Error>?
    var clock: OSAllocatedUnfairLock<TrainingWrite>?
    var draws = 0

    init(_ inputs: JSON, _ url: URL) throws {
        self.url = url
        store = try WorkoutStore(url: url)
        backups = try XCTUnwrap(inputs["backups"].elements)
        incoming = inputs["incoming"].elements ?? []
        let id = try XCTUnwrap(backups.first?["spaces"].elements?.first?["id"].text)
        destination = ShownSpace(owner: .account("synthetic"), id: id, generation: 1)
        server = try RestoredGoalServer(incoming, destination)
    }

    func snapshot() async throws -> JSON {
        try await store.command(in: space) { try $0.goalState() }
    }

    func sync(_ write: TrainingWrite, resolution: GoalResolution? = nil, writable: Set<RecordKind>? = nil) async throws {
        try await Replicator(store: store, transport: server).syncSpace(
            in: space, writable: writable, resolution: resolution, stamp: { write })
    }

    func file(_ backup: JSON, _ write: TrainingWrite) async throws -> PhoneRestorePreview {
        let file = try BackupFile(backup.jsonData(), now: write.at)
        let shown: JSON? = space == .local ? nil : ["id": .string(space.id), "role": "trainer", "personal": true]
        return try await store.command(in: space) { try $0.previewRestore(file, includeAccount: true, shown: shown) }
    }

    mutating func step(_ operation: JSON, peerURL: URL) async throws {
        let op = try XCTUnwrap(operation["op"].text)
        let args = try XCTUnwrap(operation["args"].elements)
        let ids = try XCTUnwrap(operation["ids"].elements)
        let source = try Draws(ids)
        let write = try TrainingWrite(at: Int64(XCTUnwrap(operation["at"].int)), ids: source)
        let label: String?
        switch op {
        case "restore", "preview":
            let index = try XCTUnwrap(args.first?.int)
            let selected = try await file(backups[index], write)
            if op == "preview" {
                let keys: [JSON] = try XCTUnwrap(selected.plan["put"].elements).map {
                    ["kind": $0["kind"], "id": $0["row"]["id"]]
                }
                observations.append((preview == nil ? "preview" : "repreview", .array(keys)))
                preview = selected
                label = nil
            } else {
                let count = try await store.confirmPhoneRestore(selected, write)
                if index == 1 { XCTAssertEqual(count, 0) }
                label = index == 1 ? "reapplied" : nil
            }
        case "applyPreview":
            do {
                _ = try await store.confirmPhoneRestore(XCTUnwrap(preview), write)
                label = "applied"
            } catch PhoneBackupError.stalePreview { label = "previewChanged" }
        case "signIn":
            guard space == .local else { throw ReplayFailure.invalid }
            let generation = try XCTUnwrap(UUID(uuidString: source.nextID()))
            try await store.command(in: space) { [destination] tx in
                try tx.discover(destination, generation: generation)
            }
            space = destination
            try await sync(write)
            label = nil
        case "discover":
            guard !discovering, space == .local else { throw ReplayFailure.invalid }
            discovering = true
            label = nil
        case "finishDiscovery":
            guard discovering else { throw ReplayFailure.invalid }
            let generation = try XCTUnwrap(UUID(uuidString: source.nextID()))
            try await store.command(in: space) { [destination] tx in
                try tx.discover(destination, generation: generation)
            }
            space = destination
            discovering = false
            label = nil
        case "stage":
            let (events, signal) = AsyncStream<Void>.makeStream()
            let current = OSAllocatedUnfairLock(initialState: write)
            clock = current
            await server.holdEmpty(pageSize: try XCTUnwrap(args.first?.int), signal: signal)
            let task = Task { [store, server, space] in
                defer { signal.finish() }
                try await Replicator(store: store, transport: server).syncSpace(in: space) {
                    current.withLock { $0 }
                }
            }
            var iterator = events.makeAsyncIterator()
            guard await iterator.next() != nil else {
                try await task.value
                throw ReplayFailure.invalid
            }
            suspended = task
            let state = try await snapshot()
            let staged = try XCTUnwrap(state["staged"].elements).sorted { $0["rev"].int! < $1["rev"].int! }
            XCTAssertEqual(staged, incoming)
            XCTAssertEqual(state["cursor"]["rev"], incoming.last?["rev"])
            label = nil
        case "logSet", "clearGoalOverride", "setGoalOverride", "quickSwap":
            try await store.command(in: space) { try $0.edit(op, args, write) }
            label = nil
        case "settle", "retry":
            do {
                if let task = suspended {
                    suspended = nil
                    clock?.withLock { $0 = write }
                    await server.resume()
                    try await task.value
                } else {
                    try await sync(write)
                }
                label = op == "retry" ? "retry" : "settled"
            } catch is GoalConflict {
                let sent = await server.pushes
                XCTAssertEqual(sent, 0)
                label = "conflict"
            }
        case "reopen":
            store = try WorkoutStore(url: url)
            label = "reopened"
        case "freshPeer":
            let peer = try WorkoutStore(url: peerURL, initialSpace: space)
            _ = try await Replicator(store: peer, transport: server).replicate(
                .space, in: peer.shownSpace(), pullOnly: true)
            let state = try await peer.command(in: peer.shownSpace()) { try $0.goalState() }
            observations.append(("peer", state))
            label = nil
        default: throw ReplayFailure.invalid
        }
        if let label {
            let state = try await snapshot()
            observations.append((label, state))
        }
        XCTAssertTrue(source.remaining.withLock { $0.isEmpty }, op)
        draws += ids.count
    }
}

private func compareGoals(_ actual: JSON, _ expected: JSON, _ location: String) throws {
    guard actual != expected else { return }
    if let a = actual.fields, let b = expected.fields, a.keys == b.keys {
        for key in a.keys.sorted() { try compareGoals(a[key]!, b[key]!, location + "." + (try key.requireString())) }
    } else if let a = actual.elements, let b = expected.elements, a.count == b.count {
        for i in a.indices { try compareGoals(a[i], b[i], "\(location)[\(i)]") }
    } else {
        func render(_ v: JSON) throws -> String { String(decoding: try v.jsonData().prefix(500), as: UTF8.self) }
        XCTFail(try "\(location) expected \(render(expected)), got \(render(actual))")
        throw ReplayFailure.mismatch
    }
}

extension WorkoutStoreTests {
    func testRestoredGoalManifest() async throws {
        let manifest = try readGoalFixture("v1-manifest")
        XCTAssertEqual(manifest["version"], 1)
        XCTAssertEqual(manifest["source"], "b3f6d119e9a43e9bd8d9133003802a4772455183")
        let cases = try XCTUnwrap(manifest["cases"].fields)
        XCTAssertEqual(cases.count, 12)
        let dir = try XCTUnwrap(Bundle.module.resourceURL).appending(path: "restored-goals/v1")
        let names = try cases.keys.map { try $0.requireString() }.sorted()
        let stems = names.map { $0.replacingOccurrences(of: " ", with: "-") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(),
                       stems.map { $0 + ".json" }.sorted())
        for (name, stem) in zip(names, stems) {
            let fixture = try readGoalFixture("v1/" + stem)
            XCTAssertEqual(fixture["name"].text, name)
            XCTAssertEqual(fixture["version"], manifest["version"])
            XCTAssertEqual(fixture["source"], manifest["source"])
            let coverage = try XCTUnwrap(cases[name])
            let inputs = fixture["inputs"]
            let operations = try XCTUnwrap(inputs["operations"].elements)
            XCTAssertEqual(.array(operations.map { $0["op"] }), coverage["operations"], name)
            var replay = try GoalReplay(inputs, temporaryStoreURL())
            let peerURL = try temporaryStoreURL()
            do {
                for op in operations { try await replay.step(op, peerURL: peerURL) }
                XCTAssertEqual(replay.draws, coverage["draws"].int, name)
                XCTAssertEqual(replay.incoming.count, coverage["incomingRows"].int, name)
                let sizes = try replay.backups.map { file in
                    try XCTUnwrap(file["spaces"].elements?.first?["records"].fields).values.reduce(0) {
                        $0 + ($1.elements?.count ?? 0)
                    }
                }
                XCTAssertEqual(sizes, coverage["backupRows"].elements?.compactMap(\.int), name)
                let labels = replay.observations.map(\.0)
                XCTAssertEqual(.strings(labels), coverage["expected"], name)
                XCTAssertEqual(Set(labels).count, labels.count)
                let expected = try XCTUnwrap(fixture["expected"].fields)
                XCTAssertEqual(labels.sorted(), try expected.keys.map { try $0.requireString() }.sorted())
                var prior = [String: JSON](), logs = JSON.Fields()
                for (label, observation) in replay.observations {
                    let reference = try XCTUnwrap(expected[label])
                    if let key = reference["sameAs"].text {
                        try compareGoals(observation, XCTUnwrap(prior[key]), "\(name).\(label)")
                    } else {
                        try compareGoals(observation, reference, "\(name).\(label)")
                        if let plans = observation["plans"].elements {
                            XCTAssertEqual(plans.count, coverage["plans"].int)
                            logs[label] = .integer(Int64(try XCTUnwrap(observation["logs"].elements).count))
                        }
                    }
                    prior[label] = observation
                }
                XCTAssertEqual(.object(logs), coverage["logs"])
                print("Restored goals \(name): \(operations.count) operations, \(replay.draws) draws, \(labels)")
            } catch {
                replay.suspended?.cancel()
                await replay.server.resume()
                XCTFail("\(name): \(error)")
            }
        }
    }
}


private let decisionTime: Int64 = 1_735_689_607_000

private extension GoalReplay {
    func decide(_ preview: PhoneRestorePreview?, _ resolution: GoalResolution? = nil,
                at: Int64 = decisionTime) async throws {
        if let preview {
            _ = try await store.confirmPhoneRestoreWithSnapshot(preview, stamp("unused", at), resolution: resolution)
        } else {
            try await sync(stamp("unused", at), resolution: resolution)
        }
    }

    func conflict(_ preview: PhoneRestorePreview?) async throws -> GoalConflict {
        do { try await decide(preview) }
        catch let review as GoalConflict { return review }
        XCTFail("expected held training")
        throw ReplayFailure.invalid
    }

    func secondFile() async throws -> PhoneRestorePreview? {
        if space == .local { return try await file(backups[1], stamp("unused", decisionTime)) }
        return nil
    }
}

extension WorkoutStoreTests {
    // Add a local set on the third slot of the incoming trained week.
    // Both sources have a different goal AND generated sibling values.
    private func trainedWeek(file: Bool) async throws -> GoalReplay {
        let inputs = try readGoalFixture("v1/trained-siblings-" + (file ? "stale" : "sync"))["inputs"]
        var replay = try GoalReplay(inputs, temporaryStoreURL())
        let peerURL = try temporaryStoreURL()
        for op in try XCTUnwrap(inputs["operations"].elements) {
            if op["op"] == "applyPreview" || op["op"] == "settle" { break }
            try await replay.step(op, peerURL: peerURL)
        }
        let state = try await replay.snapshot()
        let plan = try XCTUnwrap(state["plans"].elements?.first { $0["week"] == 4 && $0["setNumber"] == 3 })
        XCTAssertEqual(plan["goalWeight"], 50)
        try await replay.store.command(in: replay.space) { tx in
            try tx.edit("logSet", [plan["id"], ["weight": 50, "reps": 5]], stamp("local-log", decisionTime - 1000))
        }
        if !file {
            try await replay.step(["op": "settle", "at": .integer(decisionTime), "ids": .array([]),
                                   "args": .array([])], peerURL: peerURL)
            XCTAssertEqual(replay.observations.last?.0, "conflict")
        }
        return replay
    }

    func testRestoredGoalChooseEitherSideAfterReopenAndCommitFailure() async throws {
        for file in [false, true] {
            for side in [GoalSide.local, .incoming] {
                var run = try await trainedWeek(file: file)
                let before = try await run.snapshot()
                let first = try await run.conflict(run.secondFile())
                XCTAssertNil(first.blocked)
                XCTAssertNil(first.keepBothCopies())
                XCTAssertEqual(first.groups.map(\.week), [4])
                XCTAssertEqual(first.groups[0].sets.map { $0.local["setNumber"] }, [1, 2, 3])
                run.store = try WorkoutStore(url: run.url)
                let preview = try await run.secondFile()
                do {
                    try await run.decide(preview, GoalResolution(review: first, sides: [side]))
                    XCTFail("old connection")
                } catch GoalReviewError.changed {}
                let review = try await run.conflict(preview)
                let resolution = GoalResolution(review: review, sides: [side])
                if !file {
                    do {
                        try await run.sync(stamp("unused", decisionTime), resolution: resolution, writable: [.setLogs])
                        XCTFail("no plan permission")
                    } catch let held as GoalConflict { XCTAssertEqual(held.blocked, .ownership) }
                }
                try await run.store.withWriter { db in
                    try db.execute("""
                        CREATE TEMP TRIGGER fail_goals BEFORE UPDATE OF version ON shown_space
                        BEGIN SELECT RAISE(ABORT, 'after regeneration'); END
                        """)
                }
                do {
                    try await run.decide(preview, resolution)
                    XCTFail("commit failure")
                } catch StoreError.sqlite(_, _, let message) { XCTAssertTrue(message.contains("after regeneration")) }
                try await run.store.withWriter { try $0.execute("DROP TRIGGER fail_goals") }
                let rolledBack = try await run.snapshot()
                XCTAssertEqual(rolledBack, before)
                let pushes = await run.server.pushes
                XCTAssertEqual(pushes, 0)

                try await run.decide(preview, resolution)
                let result = try await run.snapshot()
                let week = try XCTUnwrap(result["plans"].elements).filter { $0["week"] == 4 }
                XCTAssertEqual(week.map { $0["goalWeight"] }, side == .local ? [50, 50, 50] : [45, 45, 45])
                XCTAssertEqual(week.first?["override"]["weight"], side == .local ? 60 : 80)
                let logs = try XCTUnwrap(result["logs"].elements)
                XCTAssertEqual(logs.count, 5)
                let actuals: [JSON] = [45, 50]
                for (row, weight) in zip(week.dropFirst(), actuals) {
                    let matches = logs.filter { $0["setPlanId"] == row["id"] }
                    XCTAssertEqual(matches.map { $0["actualWeight"] }, [weight])
                    XCTAssertEqual(matches.first?["actualReps"], 5)
                }
                if file {
                    let chosen = try XCTUnwrap(week.first)
                    let markers = try XCTUnwrap(result["markers"].elements)
                    let marker = markers.first { $0["key"].text == "restore.goal:" + chosen["id"].text! }
                    if side == .incoming { XCTAssertEqual(marker?["value"]["at"], chosen["updatedAt"]) }
                    else { XCTAssertNil(marker) }
                    let repeated = try await run.secondFile()
                    XCTAssertEqual(repeated?.changes, 0)
                } else {
                    XCTAssertEqual(result["markers"], .array([]))
                    XCTAssertEqual(result["pending"], 0)
                    XCTAssertEqual(result["loading"], .null)
                    do {
                        try await run.decide(nil, resolution)
                        XCTFail("resolution was already consumed")
                    } catch GoalReviewError.changed {}
                    try await run.sync(stamp("unused", decisionTime + 1))
                    try await run.step(["op": "freshPeer", "at": .integer(decisionTime + 2),
                                        "ids": .array([]), "args": .array([])], peerURL: temporaryStoreURL())
                    XCTAssertEqual(run.observations.last?.1, result)
                }
            }
        }
    }

    func testRestoredGoalStagedPerSideConflictSurvivesReopenWithoutSendingOrLosingLogs() async throws {
        var run = try await trainedWeek(file: false)
        let first = try await run.conflict(nil)
        XCTAssertNil(first.blocked)
        let group = try XCTUnwrap(first.groups.first)
        XCTAssertEqual(group.goals(for: .local).first?.effective.weight, 60)
        let decision = try XCTUnwrap(first.resolution([0: .local]))
        let original = try await run.snapshot()
        let exercise = try XCTUnwrap(original["staged"].elements?.first { $0["kind"] == "exercises" }?["data"])
        func setIncoming(_ flags: JSON, revision: Int64) async throws {
            var fields = try XCTUnwrap(exercise.fields)
            fields["perSide"] = flags
            fields["updatedAt"] = .integer(decisionTime)
            let payload = String(decoding: try JSON.object(fields).jsonData(), as: UTF8.self)
            try await run.store.command(in: run.space) { tx in
                try tx.stage(.exercises, payload: payload, revision: revision)
            }
        }

        for (index, field) in ["weight", "amount"].enumerated() {
            try await setIncoming(.object([RecordKey(field): true]), revision: Int64(100 + index))
            let before = try await run.snapshot()
            let conflict = try await run.conflict(nil)
            XCTAssertEqual(conflict.blocked, .perSide)
            XCTAssertNil(conflict.resolution([0: .incoming]))
            do {
                try await run.decide(nil, decision)
                XCTFail("a previous choice must not bypass incompatible settings")
            } catch let held as GoalConflict { XCTAssertEqual(held.blocked, .perSide) }
            run.store = try WorkoutStore(url: run.url)
            let after = try await run.snapshot()
            XCTAssertEqual(after, before)
            let held = try await run.conflict(nil)
            XCTAssertEqual(held.blocked, .perSide)
            let pushes = await run.server.pushes
            XCTAssertEqual(pushes, 0)
        }
        try await setIncoming(["weight": false, "amount": false], revision: 102)
        let compatible = try await run.conflict(nil)
        XCTAssertNil(compatible.blocked)
        XCTAssertNotNil(compatible.resolution([0: .local]))
        let result = try await run.snapshot()
        for key in ["plans", "logs", "markers", "pending", "loading"] { XCTAssertEqual(result[key], original[key]) }
    }

    func testRestoredGoalCopyRequiresEveryPermissionAndCommitsAtomically() async throws {
        let run = try await trainedWeek(file: false)
        try await run.store.command(in: run.space) { tx in
            try tx.db.execute("DELETE FROM staged WHERE kind = 'days'")
        }
        let before = try await run.snapshot()
        let blocked = try await run.conflict(nil)
        XCTAssertEqual(blocked.blocked, .incompatible)
        let keep = try XCTUnwrap(blocked.keepBothCopies())
        let write = TrainingWrite(at: decisionTime, ids: try Draws((0..<200).map { .string("id\($0)") }))
        for permissions in [Set<RecordKind>([.setLogs]), Set(RecordSet.space.kinds).subtracting([.noteReplies])] {
            do {
                try await run.sync(write, resolution: keep, writable: permissions)
                XCTFail("partial write access")
            } catch let change as GoalConflict {
                XCTAssertNil(change.keepBothCopies())
                XCTAssertTrue(change.copyNames.isEmpty)
            }
        }
        do {
            try await run.sync(stamp("unused", decisionTime + 86_400_000), resolution: keep)
            XCTFail("the displayed name has changed")
        } catch let later as GoalConflict { XCTAssertNotEqual(later.copyNames, blocked.copyNames) }
        try await run.store.withWriter { db in
            try db.execute("""
                CREATE TEMP TRIGGER fail_copy BEFORE DELETE ON loading
                BEGIN SELECT RAISE(ABORT, 'after copy'); END
                """)
        }
        do {
            try await run.sync(write, resolution: keep)
            XCTFail("commit failure")
        } catch StoreError.sqlite(_, _, let message) { XCTAssertTrue(message.contains("after copy")) }
        try await run.store.withWriter { try $0.execute("DROP TRIGGER fail_copy") }
        let rolledBack = try await run.snapshot()
        XCTAssertEqual(before, rolledBack)
        let pushes = await run.server.pushes
        XCTAssertEqual(pushes, 0)
        try await run.sync(write, resolution: keep)
        let done = try await run.snapshot()
        let logs = try XCTUnwrap(done["logs"].elements)
        XCTAssertTrue(logs.contains { $0.id.isDeviceCopy && $0["actualWeight"] == 50 })
        XCTAssertFalse(logs.contains { $0.id == "local-log" })
        let fresh = try await run.store.command(in: run.space) { try $0.historyRows(.programs) }
        XCTAssertEqual(fresh.filter { $0.id.isDeviceCopy }.count, 1)
    }

    func testRestoredGoalCopyFollowsMovedRecordsAcrossProgramsAndRejectsStagedCollisions() async throws {
        let run = try await trainedWeek(file: false)
        let source = try await run.store.command(in: run.space) { tx -> String in
            let program = try XCTUnwrap(tx.historyRows(.programs).first?["id"].text)
            // The next two programs have no conflicting goals themselves.
            // Moving A's day into B, then B's day into C, puts both at risk.
            for id in ["side-b", "side-c"] { try tx.insert(.programs, block(id)) }
            try tx.write(.days, day("moved-a", program))
            try tx.write(.days, day("moved-b", "side-b"))
            try tx.db.execute("DELETE FROM staged WHERE kind = 'days'")
            let moved = [day("moved-a", "side-b"), day("moved-b", "side-c")]
            for (index, row) in moved.enumerated() {
                try tx.stage(.days, payload: String(decoding: row.jsonData(), as: UTF8.self), revision: Int64(200 + index))
            }
            return program
        }
        let blocked = try await run.conflict(nil)
        XCTAssertEqual(blocked.copyNames.count, 3)
        XCTAssertTrue(blocked.copyNames.contains { $0.hasPrefix("side-c (device copy ") })
        let original = try await run.snapshot()
        let staged = try XCTUnwrap(original["staged"].elements)
        let first = try XCTUnwrap([source, "side-b", "side-c"].sorted().first)
        let orphan = day("outsider", "devcopy-fixed-" + first)
        try await run.store.command(in: run.space) { tx in
            try tx.stage(.days, payload: String(decoding: orphan.jsonData(), as: UTF8.self), revision: 203)
        }
        let changed = try await run.conflict(nil)
        let keep = try XCTUnwrap(changed.keepBothCopies())
        let before = try await run.snapshot()
        XCTAssertEqual(before["staged"].elements?.count, staged.count + 1)
        do {
            try await run.sync(stamp("fixed", decisionTime), resolution: keep)
            XCTFail("a staged orphan would attach to the new program")
        } catch ProgramFileError.collision {}
        let after = try await run.snapshot()
        XCTAssertEqual(after, before)
        let pushes = await run.server.pushes
        XCTAssertEqual(pushes, 0)
        let ids = try Draws((0..<400).map { .string("fresh\($0)") })
        try await run.sync(TrainingWrite(at: decisionTime, ids: ids), resolution: keep)
        try await run.store.command(in: run.space) { tx in
            let copies = try tx.historyRows(.programs).filter { $0.id.isDeviceCopy }
            XCTAssertEqual(copies.count, 3)
            let days = try tx.historyRows(.days)
            for (key, owner) in [("moved-a", source), ("moved-b", "side-b")] {
                let child = try XCTUnwrap(days.first { $0.id.isDeviceCopy && $0["name"] == "A" &&
                    $0["id"].text?.hasSuffix("-" + key) == true })
                XCTAssertTrue(child["programId"].text?.hasSuffix("-" + owner) == true)
            }
            XCTAssertEqual(days.first { $0["id"] == "moved-a" }?["programId"], "side-b")
            XCTAssertEqual(days.first { $0["id"] == "moved-b" }?["programId"], "side-c")
        }
    }

    func testRestoredGoalStaleAndIncompatibleReviewNeverAuthorizesMerge() async throws {
        let run = try await trainedWeek(file: false)
        let first = try await run.conflict(nil)
        try await run.store.command(in: run.space) { tx in
            try tx.db.execute("UPDATE staged SET revision = revision + 1 WHERE kind = 'setPlans'")
        }
        do {
            try await run.decide(nil, GoalResolution(review: first, sides: [.incoming]))
            XCTFail("staged revision changed")
        } catch GoalReviewError.changed {}
        let fresh = try await run.conflict(nil)
        let before = try await run.snapshot()
        var fields = try XCTUnwrap(before["logs"].elements?.first { $0["id"] == "local-log" }?.fields)
        fields["updatedAt"] = .integer(decisionTime)
        fields["deletedAt"] = .integer(decisionTime)
        fields["dirty"] = nil
        let competing = String(decoding: try JSON.object(fields).jsonData(), as: UTF8.self)
        try await run.store.command(in: run.space) { tx in
            try tx.stage(.setLogs, payload: competing, revision: 100)
        }
        do {
            try await run.decide(nil, GoalResolution(review: fresh, sides: [.local]))
            XCTFail("log collision")
        } catch let held as GoalConflict { XCTAssertEqual(held.blocked, .incompatible) }
        try await run.store.command(in: run.space) { tx in
            try tx.db.execute("DELETE FROM staged WHERE kind = 'setLogs' AND id = 'local-log'")
            try tx.db.execute("DELETE FROM staged WHERE kind = 'days'")
        }
        let missing = try await run.conflict(nil)
        XCTAssertEqual(missing.blocked, .incompatible)
        let after = try await run.snapshot()
        XCTAssertEqual(before["logs"], after["logs"])
        XCTAssertEqual(before["markers"], after["markers"])
        XCTAssertEqual(before["plans"], after["plans"])
        let sends = await run.server.pushes
        XCTAssertEqual(sends, 0)
    }
}

extension WorkoutStoreTests {
    func testRestoredGoalLegacyPlanBaselinePredatesGenerationAndRollsBackWithFile() async throws {
        let url = try temporaryStoreURL()
        var store = try WorkoutStore(url: url)
        var fields = try XCTUnwrap(manual.fields)
        fields["override"] = ["weight": 60, "reps": 5, "propagate": false]
        fields["goalWeight"] = 25
        fields["updatedAt"] = 10
        let backup = try BackupRules.phoneSnapshot([
            .programs: [block("p")], .days: [day("d", "p")], .exercises: [exercise], .setPlans: [.object(fields)]
        ], at: 10).jsonData()
        let preview = try await store.previewPhoneRestore(backup, in: .local, includeAccount: false, now: 100)
        try await store.withWriter { db in
            try db.execute("""
                CREATE TEMP TRIGGER fail_baseline AFTER INSERT ON restored_goals
                BEGIN SELECT RAISE(ABORT, 'baseline failure'); END
                """)
        }
        do {
            _ = try await store.confirmPhoneRestore(preview, stamp("unused", 100))
            XCTFail("expected failure during restore")
        } catch StoreError.sqlite(_, _, let message) { XCTAssertTrue(message.contains("baseline failure")) }
        try await store.withWriter { db in
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 0)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM restored_goals"), 0)
            try db.execute("DROP TRIGGER fail_baseline")
        }
        _ = try await store.confirmPhoneRestore(preview, stamp("unused", 100))
        store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            let saved = try tx.savedGoals()
            XCTAssertEqual(saved.count, 1)
            XCTAssertEqual(saved[manual.id]?["at"], 10)
            let row = try XCTUnwrap(tx.liveRows(.setPlans, program: "p").first { $0.id == manual.id })
            XCTAssertEqual(row["updatedAt"], 100)
            XCTAssertEqual(row["goalWeight"], 20)
            XCTAssertEqual(row["override"]["weight"], 60)
        }
        let exported = try await store.exportPhoneBackup(in: .local, at: 101)
        let parsed = try JSON(json: exported)
        let rows = try XCTUnwrap(parsed["spaces"].elements?.first?["records"]["setPlans"].elements)
        XCTAssertEqual(rows.count, 2)
        XCTAssertFalse(String(decoding: exported, as: UTF8.self).contains("restore.goal"))
        let second = try BackupRules.phoneSnapshot([.setPlans: [manual]], at: 50).jsonData()
        let next = try await store.previewPhoneRestore(second, in: .local, includeAccount: false, now: 101)
        XCTAssertEqual(next.changes, 1)
        _ = try await store.confirmPhoneRestore(next, stamp("unused", 101))
        try await store.command(in: .local) { tx in
            let row = try XCTUnwrap(tx.liveRows(.setPlans, program: "p").first { $0.id == manual.id })
            XCTAssertEqual(row, manual)
            XCTAssertEqual(try tx.savedGoals()[manual.id]?["at"], 50)
        }
    }

    func testRestoredGoalPropagationRecreationAndNewerLogTombstone() async throws {
        let inputs = try readGoalFixture("v1/trained-siblings-stale")["inputs"]
        var run = try GoalReplay(inputs, temporaryStoreURL())
        try await run.step(XCTUnwrap(inputs["operations"].elements?.first), peerURL: temporaryStoreURL())
        let records = try XCTUnwrap(run.backups[1]["spaces"].elements?.first?["records"])
        let log = try XCTUnwrap(records["setLogs"].elements?.first)
        let write = stamp("unused", decisionTime)
        try await run.store.command(in: .local) { tx in
            let id = try XCTUnwrap(log["programId"].key)
            let exercise = try XCTUnwrap(log["exerciseId"].key)
            let prior = SlotID.plan(exercise, week: 1, set: 1)
            let later = SlotID.plan(exercise, week: 4, set: 1)
            let untouched = SlotID.plan(exercise, week: 4, set: 2)
            XCTAssertTrue(try tx.hasBaseline(later))
            try tx.setGoal(program: id, plan: prior, weight: 90, reps: 8, future: true, write)
            XCTAssertFalse(try tx.hasBaseline(prior))
            XCTAssertFalse(try tx.hasBaseline(later))
            XCTAssertTrue(try tx.hasBaseline(untouched))
            let plan = try XCTUnwrap(tx.liveRows(.setPlans, program: id).first { $0.id == untouched })
            try tx.revise(.setPlans, plan, write) { $0["deletedAt"] = write.time }
            try tx.regenerate(id, write)
            XCTAssertFalse(try tx.hasBaseline(untouched))
            XCTAssertEqual(try tx.liveRows(.setPlans, program: id).first { $0.id == untouched }?["createdAt"], write.time)
            let saved = try tx.savedGoals()
            XCTAssertEqual(try tx.goalSelection(saved, logs: [log]).trained.count, 1)
            try tx.revise(.setLogs, log, write) { $0["deletedAt"] = write.time }
            XCTAssertTrue(try tx.goalSelection(saved, logs: [log]).trained.isEmpty)
        }
    }

    func testRestoredGoalUpgradeFromNinePreservesStagingAndNeverInventsProvenance() async throws {
        let url = try temporaryStoreURL()
        let db = try Database(url: url)
        for (index, migrate) in Database.migrations.prefix(9).enumerated() {
            try migrate(db, home)
            try db.execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
        }
        let tx = StoreCommand(db: db, space: home, version: 1, loading: nil, receiving: nil)
        try tx.write(.programs, block("p"))
        try tx.write(.setPlans, manual)
        _ = try tx.prepareFirstLoad()
        try tx.stage(.setPlans, payload: String(decoding: manual.jsonData(), as: UTF8.self))
        try db.execute("ALTER TABLE staged ADD COLUMN revision INTEGER")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 9)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM sqlite_schema WHERE name = 'restored_goals'"), 0)
        try db.execute("ALTER TABLE staged DROP COLUMN revision")
        let store = try WorkoutStore(url: url)
        let copy = try Database(url: url.appendingPathExtension("v9.recovery"), readOnly: true)
        XCTAssertEqual(try copy.integer("SELECT max(version) FROM migrations"), 9)
        XCTAssertEqual(try copy.integer("SELECT count(*) FROM staged"), 1)
        try await store.command(in: home) { command in
            XCTAssertEqual(try command.db.integer("SELECT max(version) FROM migrations"), 13)
            XCTAssertEqual(try command.pendingKeys(.setPlans), [manual.id])
            XCTAssertTrue(try command.savedGoals().isEmpty)
            XCTAssertEqual(try command.stagedRow(.setPlans, id: manual.id), manual)
            XCTAssertEqual(try command.db.integer("SELECT count(revision) FROM staged"), 0)
        }
    }
}
