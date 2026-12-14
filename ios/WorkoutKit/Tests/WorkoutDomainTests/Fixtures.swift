import Foundation
import XCTest

@testable import WorkoutDomain

typealias JSON = RecordValue

struct Manifest: Decodable {
    struct Entry: Decodable {
        let name, file: String
        let steps: Int
    }
    struct Operation: Decodable {
        let op: String
        let steps: Int
    }
    let format: String
    let formatVersion: Int
    let cases: [Entry]
    let kindOrder: [String]
    let operations: [Operation]
}

struct Fixture {
    struct Checkpoint {
        let afterStep: Int
        let rows: JSON
    }
    let name, zone, format: String
    let formatVersion: Int
    let initial, expected, ids: JSON
    let setup, actions: [JSON]
    let checkpoints: [Checkpoint]

    private static func data(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json"), name)
        return try Data(contentsOf: url)
    }

    static func manifest() throws -> Manifest {
        try JSONDecoder().decode(Manifest.self, from: data("manifest"))
    }

    static func load(_ name: String) throws -> Fixture {
        let root = try JSON(json: data(name))
        return try Fixture(
            name: root.requiredString("name"), zone: root.requiredString("zone"), format: root.requiredString("format"),
            formatVersion: root.requiredInt("formatVersion"), initial: root["initial"], expected: root["expected"],
            ids: root["ids"], setup: XCTUnwrap(root["setup"].elements), actions: XCTUnwrap(root["actions"].elements),
            checkpoints: XCTUnwrap(root["checkpoints"].elements).map {
                try Checkpoint(afterStep: $0.requiredInt("afterStep"), rows: $0["rows"])
            })
    }

    func localDates() throws -> LocalDates {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return LocalDates(calendar: calendar)
    }
}

struct References {
    var results = [Int: JSON]()
    func resolve(_ value: JSON) throws -> JSON {
        if let array = value.elements { return .array(try array.map(resolve)) }
        guard let object = value.fields else { return value }
        guard let ref = object["$ref"]?.text else { return .object(try object.mapValues(resolve)) }
        let match = try XCTUnwrap(ref.wholeMatch(of: /step:([0-9]+)\.result((?:\.[^.]+)*)/), ref)
        var x = try XCTUnwrap(results[try XCTUnwrap(Int(match.1))], ref)
        for part in match.2.split(separator: ".") {
            if let a = x.elements, let i = Int(part), a.indices.contains(i) {
                x = a[i]
            } else {
                x = try XCTUnwrap(x.fields?[String(part)], ref)
            }
        }
        guard var fields = x.fields else { return x }
        for key in value["$without"].elements ?? [] { fields[try XCTUnwrap(key.key)] = nil }
        if let merge = try resolve(value["$merge"]).fields { fields.merge(merge) { _, new in new } }
        return .object(fields)
    }
}

/// A source per step. Skipped commands advance the counter by their recorded draws.
final class Counter: IDSource, @unchecked Sendable {
    private let lock = NSLock()
    private let offset: Int
    private var values = [String]()
    init(offset: Int) { self.offset = offset }
    var drawn: [String] { lock.withLock { values } }
    func nextID() -> String {
        lock.withLock {
            let id = String(format: "00000000-0000-4000-8000-%012d", offset + values.count + 1)
            values.append(id)
            return id
        }
    }
}

extension JSON {
    func requiredString(_ key: String) throws -> String { try XCTUnwrap(self[key].text, key) }
    func requiredInt(_ key: String) throws -> Int { try XCTUnwrap(self[key].int, key) }
    func ms(_ key: String) throws -> Int64 { Int64(try requiredInt(key)) }
    static func count(_ n: Int) -> JSON { .integer(Int64(n)) }
    var times: WorkoutTimes {
        get throws {
            try WorkoutTimes(
                startedAt: XCTUnwrap(self["startedAt"].number), endedAt: XCTUnwrap(self["endedAt"].number),
                activeMs: XCTUnwrap(self["activeMs"].number))
        }
    }
}
