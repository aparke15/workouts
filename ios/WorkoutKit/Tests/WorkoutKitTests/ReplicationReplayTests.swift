import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

private typealias JSON = RecordValue
private enum ReplayError: Error { case mismatch, offline }

private func requireEqual(_ actual: JSON, _ expected: JSON, _ label: String, line: UInt = #line) throws {
    guard actual != expected else { return }
    func render(_ value: JSON) throws -> String { String(decoding: try value.jsonData(), as: UTF8.self) }
    XCTFail(try "\(label)\nexpected \(render(expected))\nactual \(render(actual))", line: line)
    throw ReplayError.mismatch
}

private func write(_ writes: JSON, to store: WorkoutStore, in space: ShownSpace) async throws {
    for write in writes.elements ?? [] {
        let kind = try XCTUnwrap(write["kind"].text.flatMap(RecordKind.init(rawValue:)))
        let data = write["data"]
        try await store.command(in: space) { tx in
            if write["clean"] == true { try tx.acceptRemote(kind, data: data) }
            else { try tx.write(kind, data) }
        }
    }
}

/// The script sees exchanges only. No expected state or server rules are
/// available to it. A mismatch fails before injecting writes or replying.
private actor Transcript: SyncTransport {
    let exchanges: [JSON]
    let label: String
    let store: WorkoutStore
    let space: ShownSpace
    let set: RecordSet
    private(set) var index = 0

    init(_ exchanges: [JSON], label: String, store: WorkoutStore, space: ShownSpace, set: RecordSet) {
        self.exchanges = exchanges
        self.label = label
        self.store = store
        self.space = space
        self.set = set
    }

    func send(_ request: Data, in destination: ShownSpace, set requested: RecordSet) async throws -> Data {
        let actual = try JSON(json: request)
        let context = "\(label), exchange \(index + 1)"
        guard destination == space, requested == set else {
            XCTFail("\(context) expected \(space) \(set), got \(destination) \(requested)")
            throw ReplayError.mismatch
        }
        guard index < exchanges.count else {
            try requireEqual(actual, .null, "\(context), unexpected request")
            throw ReplayError.mismatch
        }
        let next = exchanges[index]
        try requireEqual(actual, next["request"], context)
        index += 1
        try await write(next["beforeReply"], to: store, in: space)
        if next["response"] == "offline" { throw ReplayError.offline }
        return try next["response"].jsonData()
    }
}

extension WorkoutStoreTests {
    func testReplicationManifest() async throws {
        func load(_ name: String) throws -> JSON {
            let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json"), name)
            return try JSON(json: Data(contentsOf: url))
        }
        let manifest = try load("v1-manifest")
        XCTAssertEqual(manifest["version"], 1)
        XCTAssertEqual(manifest["source"], "b8ae2e6b2a55ef7921d081eaba47063f80431a9c")
        let cases = try XCTUnwrap(manifest["steps"].fields)
        XCTAssertEqual(cases.count, 6)
        let names = try cases.keys.map { try $0.requireString() }.sorted()
        let resources = try XCTUnwrap(Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: nil))
        XCTAssertEqual(resources.map { $0.deletingPathExtension().lastPathComponent }.sorted(),
                       (names + ["copied-goals", "goal-merge", "v1-manifest"]).sorted())
        var stepCount = 0, exchangeCount = 0
        for name in names {
            let fixture = try load(name)
            XCTAssertEqual(fixture["name"].text, name)
            XCTAssertEqual(fixture["version"], manifest["version"])
            XCTAssertEqual(fixture["source"], manifest["source"])
            for set in [RecordSet.account, .space] {
                XCTAssertEqual(fixture["registry"][set.rawValue], .strings(set.kinds.map(\.rawValue)), name)
            }
            let account = try XCTUnwrap(fixture["account"].text)
            let space = ShownSpace(owner: .account(account), id: try XCTUnwrap(fixture["space"].text))
            let url = try temporaryStoreURL()
            var store = try WorkoutStore(url: url, initialSpace: space)
            let steps = try XCTUnwrap(fixture["steps"].elements)
            XCTAssertEqual(steps.count, cases[name]?.int, name)
            for step in steps {
                stepCount += 1
                let label = name + " / " + (try XCTUnwrap(step["label"].text))
                let set = try XCTUnwrap(step["set"].text.flatMap(RecordSet.init(rawValue:)), label)
                let exchanges = try XCTUnwrap(step["exchanges"].elements, label)
                let script = Transcript(exchanges, label: label, store: store, space: space, set: set)
                try await write(step["writes"], to: store, in: space)
                var kinds = Set(set.kinds)
                if step.has("omitKind") {
                    let omitted = try XCTUnwrap(step["omitKind"].text.flatMap(RecordKind.init(rawValue:)), label)
                    XCTAssertNotNil(kinds.remove(omitted), label)
                }
                let result: JSON
                do {
                    let out = try await Replicator(store: store, transport: script).replicate(
                        set, in: space, pullOnly: step["pullOnly"] == true, supportedKinds: kinds)
                    result = [
                        "pushed": .integer(Int64(out.pushed)), "pulled": .integer(Int64(out.pulled)),
                        "refused": .integer(Int64(out.refused)),
                        "changed": .array(out.changed.map { ["kind": .string($0.kind.rawValue), "data": $0.data] }),
                    ]
                } catch ReplayError.offline {
                    result = "offline"
                    // Resume from the committed cursor, not a surviving in-memory page.
                    store = try WorkoutStore(url: url)
                } catch {
                    XCTFail("\(label), exchange \(await script.index): \(error)")
                    throw error
                }
                let consumed = await script.index
                XCTAssertEqual(consumed, exchanges.count, label)
                exchangeCount += consumed
                let expected = step["expected"]
                try requireEqual(result, expected["result"], label + " result")
                try await store.command(in: space) { tx in
                    let (rows, settings) = try tx.transcriptState(account: account, space: space, label: label)
                    try requireEqual(settings, expected["settings"], label + " settings")
                    let wanted = try XCTUnwrap(expected["rows"].elements, label)
                    XCTAssertEqual(rows.count, wanted.count, label)
                    for (row, target) in zip(rows, wanted) {
                        let key = "\(row["kind"].text ?? "?"):\(row["data"]["id"].text ?? "?")"
                        try requireEqual(row, target, label + " row " + key)
                    }
                }
            }
            print("Replication \(name): \(steps.count) steps, \(steps.reduce(0) { $0 + ($1["exchanges"].elements?.count ?? 0) }) exchanges")
        }
        XCTAssertEqual(stepCount, 19)
        XCTAssertEqual(exchangeCount, 54)
    }
}

private extension StoreCommand {
    // Read every stored row independently of the push query. These fresh
    // single-scope stores must contain no other owner's settings or payloads.
    func transcriptState(account: String, space: ShownSpace, label: String) throws -> ([JSON], JSON) {
        var settings = JSON.Fields(), rows = [JSON]()
        var refused = [RecordSet: [JSON]]()
        for kind in RecordKind.allCases {
            let values = try db.rows("""
                SELECT payload, pending, refused, owner, record_set, space FROM records WHERE kind = ?
                """, [.text(kind.rawValue)]) { row -> (JSON, String?) in
                    let data = try JSON(json: row.blob(0))
                    let pending = row.optionalInteger(1)
                    XCTAssertEqual(row.text(3), "account:" + account, label)
                    XCTAssertEqual(row.text(4), kind.set.rawValue, label)
                    XCTAssertEqual(row.text(5), kind.set == .space ? space.id : nil, label)
                    if let pending { XCTAssertTrue((1..<version).contains(pending), label) }
                    return (["kind": .string(kind.rawValue), "data": data, "dirty": .bool(pending != nil)], row.text(2))
                }.sorted { $0.0["data"].id < $1.0["data"].id }
            for (row, reason) in values {
                rows.append(row)
                if let reason {
                    refused[kind.set, default: []].append([
                        "kind": row["kind"], "id": row["data"]["id"], "reason": .string(reason),
                    ])
                }
            }
        }
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), Int64(rows.count), label)
        var cursorCount: Int64 = 0
        for set in [RecordSet.account, .space] {
            let key = set == .account ? "sync.account:" + account : "sync.cursor:" + space.id
            let refusedKey = set == .account ? "sync.refused.account:" + account : "sync.refused:" + space.id
            if let list = refused[set] { settings[refusedKey] = .array(list) }
            guard let value = try cursor(set) else { continue }
            cursorCount += 1
            var fields: JSON.Fields = [
                "rev": .integer(value.revision), "kinds": .strings(value.knownKinds.map(\.rawValue)),
            ]
            if let catchUp = value.catchUp {
                fields["catchUp"] = ["until": .integer(catchUp.until),
                                     "known": catchUp.known.map { .strings($0.map(\.rawValue)) } ?? .null]
            }
            settings[key] = .object(fields)
        }
        XCTAssertEqual(try db.integer("SELECT count(*) FROM cursors"), cursorCount, label)
        return (rows, .object(settings))
    }
}
