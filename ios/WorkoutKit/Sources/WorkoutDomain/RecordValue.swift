import Foundation

/// JSON at the sync and file boundaries. Preserve unknown fields and distinguish
/// missing keys from explicit nulls when comparing or rewriting records.
public enum RecordValue: Sendable, Hashable, Codable {
    case null
    case bool(Bool)
    case integer(Int64)
    case fraction(Double)
    case string(String)
    case array([Self])
    case object([String: Self])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? c.decode(Int64.self) {
            self = .integer(i)
        } else if let n = try? c.decode(Double.self) {
            self = .fraction(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([Self].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: Self].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .integer(let i): try c.encode(i)
        case .fraction(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public var fields: [String: Self]? {
        if case .object(let o) = self { return o }
        return nil
    }
    public var elements: [Self]? {
        if case .array(let a) = self { return a }
        return nil
    }
    public var text: String? {
        if case .string(let s) = self { return s }
        return nil
    }
    public var number: Double? {
        switch self {
        case .integer(let i): return Double(i)
        case .fraction(let n): return n
        default: return nil
        }
    }
    public var int: Int? {
        switch self {
        case .integer(let i): Int(exactly: i)
        case .fraction(let n): Int(exactly: n)
        default: nil
        }
    }
    public static func numeric(_ n: Double) -> Self { Int64(exactly: n).map(Self.integer) ?? .fraction(n) }
    public static func strings(_ strings: [String]) -> Self { .array(strings.map(Self.string)) }

    /// Nullish access for fields where the web uses ?. or ??.
    public subscript(key: String) -> Self { fields?[key] ?? .null }
    public func has(_ key: String) -> Bool { fields?[key] != nil }
    var live: Bool { self["deletedAt"] == .null }
    var id: String { self["id"].text ?? "" }
    func selecting(_ keys: [String]) -> [String: Self] {
        (fields ?? [:]).filter { keys.contains($0.key) }
    }
}

extension RecordValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByDictionaryLiteral
{
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int64) { self = .integer(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(dictionaryLiteral elements: (String, Self)...) {
        self = .object(Dictionary(uniqueKeysWithValues: elements))
    }
}

public struct DomainError: Error, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
}
