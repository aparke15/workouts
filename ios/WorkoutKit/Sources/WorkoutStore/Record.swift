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
struct Payload: Equatable {
    let id: String
    let updatedAt: Int64
    private let createdAt: Int64?
    let deletedAt: Int64?
    private let fields: [[UInt16]: JSONValue]

    init(_ text: String) throws {
        guard case .object(let fields) = try JSONParser.parse(text),
              case .string(let units) = fields[Array("id".utf16)],
              (1...100).contains(units.count),
              ["dirty", "refused", "pending"].allSatisfy({ fields[Array($0.utf16)] == nil }) else {
            throw StoreError.invalidRecord
        }

        // IDs cross the public String API and SQLite TEXT boundary. Never let
        // replacement characters turn two different IDs into the same row.
        let id = String(decoding: units, as: UTF16.self)
        guard id.utf16.elementsEqual(units) else { throw StoreError.invalidRecord }

        func timestamp(_ key: String) throws -> Int64? {
            switch fields[Array(key.utf16)] {
            case nil, .null: return nil
            case .number(let number): return try number.milliseconds()
            default: throw StoreError.invalidRecord
            }
        }

        guard let updatedAt = try timestamp("updatedAt") else { throw StoreError.invalidRecord }
        self.id = id
        self.updatedAt = updatedAt
        createdAt = try timestamp("createdAt")
        deletedAt = try timestamp("deletedAt")
        self.fields = fields
    }

    func matches(_ stored: String) throws -> Bool {
        // Include the exact Int64 projections even when two timestamps round to the same Double.
        try self == Payload(stored)
    }
}
