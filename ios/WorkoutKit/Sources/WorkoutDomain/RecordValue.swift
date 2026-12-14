import Foundation

/// JS compares property names and IDs by UTF-16 code unit. Swift String
/// equality instead treats canonically equivalent spellings as interchangeable.
public struct RecordKey: Hashable, Comparable, Sendable, ExpressibleByStringLiteral {
    public let units: [UInt16]

    public init(utf16: [UInt16]) { units = utf16 }
    public init(_ value: String) { units = Array(value.utf16) }
    public init(stringLiteral value: String) { self.init(value) }

    /// Nil when crossing a String boundary would repair a lone surrogate.
    public var string: String? {
        let value = String(decoding: units, as: UTF16.self)
        return value.utf16.elementsEqual(units) ? value : nil
    }

    public func requireString() throws -> String {
        guard let string else { throw DomainError("ID contains an unpaired UTF-16 surrogate") }
        return string
    }

    static func + (lhs: Self, rhs: Self) -> Self { Self(utf16: lhs.units + rhs.units) }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.units.lexicographicallyPrecedes(rhs.units)
    }
}

extension Dictionary where Key == RecordKey {
    public subscript(_ field: String) -> Value? {
        get { self[RecordKey(field)] }
        set { self[RecordKey(field)] = newValue }
    }
}

/// JSON at the sync and file boundaries. Preserve unknown fields and distinguish
/// missing keys from explicit nulls when comparing or rewriting records.
public enum RecordValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case integer(Int64)
    case fraction(Double)
    case stringUnits(RecordKey)
    case array([Self])
    case object(Fields)
    public typealias Fields = [RecordKey: RecordValue]

    public static func string(_ value: String) -> Self { .stringUnits(RecordKey(value)) }

    public var fields: Fields? {
        if case .object(let o) = self { return o }
        return nil
    }
    public var elements: [Self]? {
        if case .array(let a) = self { return a }
        return nil
    }
    public var key: RecordKey? {
        if case .stringUnits(let s) = self { return s }
        return nil
    }
    public var text: String? { key?.string }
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
    public var id: RecordKey { self["id"].key ?? "" }
    func selecting(_ keys: [RecordKey]) -> Fields {
        (fields ?? [:]).filter { keys.contains($0.key) }
    }
}

extension RecordValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByDictionaryLiteral
{
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int64) { self = .integer(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(dictionaryLiteral elements: (RecordKey, Self)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

public struct DomainError: Error, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
}
