import Foundation
import WorkoutDomain

public struct ShownSpace: Sendable, Equatable {
    public enum Owner: Sendable, Equatable {
        case anonymous
        case account(String)

        // Match SQLite BINARY even for canonically equivalent spellings.
        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.namespace.utf8.elementsEqual(rhs.namespace.utf8)
        }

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

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner == rhs.owner && lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.generation == rhs.generation
    }

    var bindings: [Value] { [.text(owner.namespace), .text(id)] }

    func scope(_ set: RecordSet) -> [Value] {
        [.text(owner.namespace), .text(set.rawValue), set == .space ? .text(id) : .null]
    }

    func key(_ kind: RecordKind, _ id: RecordKey) -> [Value] {
        scope(kind.set) + [.text(kind.rawValue), id.binding]
    }
}

public enum RecordSet: String, Sendable {
    case space, account
}

public typealias RecordKind = WorkoutDomain.RecordKind

extension RecordKind {
    public var set: RecordSet {
        switch self {
        case .bodyEntries, .accountSettings, .timers, .checkIns: .account
        case .programs, .days, .exercises, .setPlans, .setLogs, .exerciseNotes, .noteReplies,
             .workouts, .programStates: .space
        }
    }
}

extension RecordKey {
    // STRICT ANY preserves the storage class. Ordinary IDs keep their v2 TEXT
    // keys. No TEXT value can alias a BLOB of big-endian UTF-16 code units.
    var binding: Value {
        if let string { return .text(string) }
        return .blob(Data(units.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] }))
    }
}

/// File timestamps follow JS numbers. Preserve existing exact Int64 values,
/// including those beyond the range of consecutive integers in a Double.
public enum StoreTimestamp: Sendable, Equatable, ExpressibleByIntegerLiteral {
    case integer(Int64), real(Double)
    public init(integerLiteral value: Int64) { self = .integer(value) }

    var binding: Value {
        switch self {
        case .integer(let i): .integer(i)
        case .real(let n): .real(n)
        }
    }
}

public struct StoredRecord: Sendable, Equatable {
    public let payload: String
    public let updatedAt: StoreTimestamp
    public let deletedAt: StoreTimestamp?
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
/// Only dirty is reserved on web. Payload keys named pending or refused are
/// independent of the SQLite columns that track local replication state.
struct Payload: Equatable {
    let id: RecordKey
    let updatedAt: StoreTimestamp
    private let createdAt: StoreTimestamp?
    let deletedAt: StoreTimestamp?
    private let fields: [[UInt16]: JSONValue]

    init(_ text: String) throws {
        guard case .object(let fields) = try JSONParser.parse(text),
              case .string(let units) = fields[Array("id".utf16)],
              (1...100).contains(units.count),
              fields[Array("dirty".utf16)] == nil else {
            throw StoreError.invalidRecord
        }

        func timestamp(_ key: String) throws -> StoreTimestamp? {
            switch fields[Array(key.utf16)] {
            case nil, .null: return nil
            case .number(let number): return try number.milliseconds()
            default: throw StoreError.invalidRecord
            }
        }

        guard let updatedAt = try timestamp("updatedAt") else { throw StoreError.invalidRecord }
        self.id = RecordKey(utf16: units)
        self.updatedAt = updatedAt
        createdAt = try timestamp("createdAt")
        deletedAt = try timestamp("deletedAt")
        self.fields = fields
    }

    func reference(_ key: String) -> Value {
        guard case .string(let units) = fields[Array(key.utf16)] else { return .null }
        return RecordKey(utf16: units).binding
    }

    func matches(_ stored: String) throws -> Bool {
        // Include the exact Int64 projections even when two timestamps round to the same Double.
        try self == Payload(stored)
    }
}
