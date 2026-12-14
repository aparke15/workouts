import Foundation

public struct ShownSpace: Sendable, Equatable {
    public enum Owner: Sendable, Equatable {
        case anonymous
        case account(String)

        var namespace: String {
            switch self {
            case .anonymous: "anonymous"
            case .account(let id): "account:" + id
            }
        }

        init?(namespace: String) {
            let prefix = "account:".utf8
            if namespace == "anonymous" {
                self = .anonymous
            } else if namespace.utf8.starts(with: prefix) {
                self = .account(String(decoding: namespace.utf8.dropFirst(prefix.count), as: UTF8.self))
            } else {
                return nil
            }
        }
    }

    public static let local = ShownSpace(owner: .anonymous, id: "local")
    public let owner: Owner
    public let id: String
    /// Counts space switches. A command from an earlier visit to this space is refused.
    public let generation: Int64

    public init(owner: Owner, id: String, generation: Int64 = 0) {
        self.owner = owner
        self.id = id
        self.generation = generation
    }

    var bindings: [Value] { [.text(owner.namespace), .text(id)] }

    func scope(_ set: RecordSet) -> [Value] {
        [.text(owner.namespace), .text(set.rawValue), set == .space ? .text(id) : .null]
    }

    func key(_ kind: RecordKind, _ id: String) -> [Value] {
        scope(kind.set) + [.text(kind.rawValue), .text(id)]
    }
}

public enum RecordSet: String, Sendable {
    case space, account
}

public enum RecordKind: String, Sendable {
    case programs, days, exercises, setPlans, setLogs, exerciseNotes, noteReplies, workouts, programStates
    case bodyEntries, accountSettings, timers, checkIns

    public var set: RecordSet {
        switch self {
        case .bodyEntries, .accountSettings, .timers, .checkIns: .account
        case .programs, .days, .exercises, .setPlans, .setLogs, .exerciseNotes, .noteReplies,
             .workouts, .programStates: .space
        }
    }
}

public struct StoredRecord: Sendable, Equatable {
    public let payload: String
    public let updatedAt: Int64
    public let deletedAt: Int64?
    public let pending: Int64?
    public let refused: String?
    public var dirty: Bool { pending != nil }
}

/// Where a pull left off, as the web's `Cursor` (src/sync/replicator.ts).
public struct SyncCursor: Sendable, Equatable {
    public struct CatchUp: Sendable, Equatable {
        public let until: Int64
        /// Nil when the web's cursor was a bare number, from before it stored kinds.
        public let known: [RecordKind]?

        public init(until: Int64, known: [RecordKind]?) {
            self.until = until
            self.known = known
        }
    }

    public let revision: Int64
    public let knownKinds: [RecordKind]
    public let catchUp: CatchUp?

    public init(revision: Int64, knownKinds: [RecordKind], catchUp: CatchUp? = nil) {
        self.revision = revision
        self.knownKinds = knownKinds
        self.catchUp = catchUp
    }
}

/// Validate the common envelope. Keep the source text, including fields unknown to this build.
struct Payload {
    private struct Header: Decodable {
        let id: String
        let updatedAt: Int64
        let createdAt: Int64?
        let deletedAt: Int64?
    }

    let id: String
    let updatedAt: Int64
    let deletedAt: Int64?
    private let fields: [Data: JSONValue]

    init(_ text: String) throws {
        let data = Data(text.utf8)
        guard let header = try? JSONDecoder().decode(Header.self, from: data),
              (1...100).contains(header.id.utf16.count),
              header.updatedAt >= 0, header.createdAt ?? 0 >= 0, header.deletedAt ?? 0 >= 0,
              case .object(let fields) = try JSONValue.parse(data),
              ["dirty", "refused", "pending"].allSatisfy({ fields[Data($0.utf8)] == nil }) else {
            throw StoreError.invalidRecord
        }
        id = header.id
        updatedAt = header.updatedAt
        deletedAt = header.deletedAt
        self.fields = fields
    }

    func matches(_ stored: String) throws -> Bool {
        try JSONValue.object(fields) == JSONValue.parse(Data(stored.utf8))
    }
}

// Keys and strings are UTF-8 bytes. `String` equality treats NFC and NFD as equal,
// while the web compares code units. A dictionary still ignores member order, and
// separate Boolean and decimal cases keep true distinct from 1 without a Double
// round trip for integer milliseconds.
private enum JSONValue: Equatable {
    case null, bool(Bool), number(Decimal), string(Data), array([JSONValue]), object([Data: JSONValue])

    static func parse(_ data: Data) throws -> JSONValue {
        var parser = JSONParser(bytes: [UInt8](data))
        let value = try parser.value(depth: 0)
        parser.skipSpace()
        guard parser.isAtEnd else { throw StoreError.invalidRecord }
        return value
    }
}

/// Foundation silently keeps one of two duplicate keys, so read the structure here.
/// Its decoder still handles string escapes and numbers.
private struct JSONParser {
    let bytes: [UInt8]
    private var index = 0
    private let decoder = JSONDecoder()

    init(bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { index == bytes.count }

    mutating func skipSpace() {
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
    }

    private mutating func consume(_ character: Unicode.Scalar) -> Bool {
        skipSpace()
        guard index < bytes.count, bytes[index] == UInt8(ascii: character) else { return false }
        index += 1
        return true
    }

    private mutating func consume(word: String) -> Bool {
        guard bytes[index...].starts(with: word.utf8) else { return false }
        index += word.utf8.count
        return true
    }

    mutating func value(depth: Int) throws -> JSONValue {
        // Records are a few levels deep. Much deeper input would overflow the actor's stack.
        guard depth <= 128 else { throw StoreError.invalidRecord }
        if consume("{") {
            var object: [Data: JSONValue] = [:]
            if consume("}") { return .object(object) }
            repeat {
                let key = try string()
                guard consume(":") else { throw StoreError.invalidRecord }
                let member = try value(depth: depth + 1)
                guard object.updateValue(member, forKey: key) == nil else { throw StoreError.invalidRecord }
            } while consume(",")
            guard consume("}") else { throw StoreError.invalidRecord }
            return .object(object)
        }
        if consume("[") {
            var array: [JSONValue] = []
            if consume("]") { return .array(array) }
            repeat { array.append(try value(depth: depth + 1)) } while consume(",")
            guard consume("]") else { throw StoreError.invalidRecord }
            return .array(array)
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: "\"") { return .string(try string()) }
        if consume(word: "null") { return .null }
        if consume(word: "true") { return .bool(true) }
        if consume(word: "false") { return .bool(false) }
        let start = index
        while index < bytes.count, "+-.eE0123456789".utf8.contains(bytes[index]) { index += 1 }
        guard let number = try? decoder.decode(Decimal.self, from: Data(bytes[start..<index])) else {
            throw StoreError.invalidRecord
        }
        return .number(number)
    }

    private mutating func string() throws -> Data {
        guard consume("\"") else { throw StoreError.invalidRecord }
        let start = index
        var escaped = false
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\\"):
                escaped = true
                index += 2
            case UInt8(ascii: "\""):
                index += 1
                if !escaped { return Data(bytes[start..<(index - 1)]) }
                guard let text = try? decoder.decode(String.self, from: Data(bytes[(start - 1)..<index])) else {
                    throw StoreError.invalidRecord
                }
                return Data(text.utf8)
            default:
                index += 1
            }
        }
        throw StoreError.invalidRecord
    }
}
