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
    }

    public static let local = ShownSpace(owner: .anonymous, id: "local")
    public let owner: Owner
    public let id: String

    public init(owner: Owner, id: String) {
        self.owner = owner
        self.id = id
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
    private let fields: [String: JSONValue]

    init(_ text: String) throws {
        let data = Data(text.utf8)
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data),
              (1...100).contains(header.id.utf16.count),
              header.updatedAt >= 0, header.createdAt ?? 0 >= 0, header.deletedAt ?? 0 >= 0,
              let fields = try? decoder.decode([String: JSONValue].self, from: data),
              fields.keys.allSatisfy({ !["dirty", "refused", "pending"].contains($0) }) else {
            throw StoreError.invalidRecord
        }
        id = header.id
        updatedAt = header.updatedAt
        deletedAt = header.deletedAt
        self.fields = fields
    }

    func matches(_ stored: String) throws -> Bool {
        try fields == JSONDecoder().decode([String: JSONValue].self, from: Data(stored.utf8))
    }
}

// A dictionary ignores member order. Separate Boolean and decimal cases keep true
// distinct from 1 and avoid a Double round trip for integer milliseconds.
private enum JSONValue: Decodable, Equatable {
    case null, bool(Bool), number(Decimal), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
        else if let number = try? value.decode(Decimal.self) { self = .number(number) }
        else if let string = try? value.decode(String.self) { self = .string(string) }
        else if let array = try? value.decode([JSONValue].self) { self = .array(array) }
        else { self = .object(try value.decode([String: JSONValue].self)) }
    }
}
