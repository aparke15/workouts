// Swift String normalizes for equality and repairs unpaired surrogates. Keep
// decoded JS code units for both object membership and string comparisons.
enum JSONValue: Equatable {
    case null, bool(Bool), number(JSONNumber), string([UInt16])
    case array([JSONValue]), object([[UInt16]: JSONValue])
}

struct JSONNumber: Equatable {
    private let token: String
    private let value: Double

    fileprivate init(_ token: String) throws {
        guard let value = Double(token), value.isFinite else { throw StoreError.invalidRecord }
        self.token = token
        self.value = value
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value }

    // Only envelope timestamps need the exact integer, including spellings like 1.2e3.
    func milliseconds() throws -> StoreTimestamp {
        if let i = try? exactInteger() { return .integer(i) }
        guard !token.hasPrefix("-") else { throw StoreError.invalidRecord }
        return Int64(exactly: value).map(StoreTimestamp.integer) ?? .real(value)
    }

    private func exactInteger() throws -> Int64 {
        if let whole = Int64(token), whole >= 0 { return whole }
        let parts = token.split(whereSeparator: { $0 == "e" || $0 == "E" })
        let digits = parts[0].filter { $0.isNumber }
        guard let first = digits.firstIndex(where: { $0 != "0" }) else { return 0 }
        guard !token.hasPrefix("-"), let last = digits.lastIndex(where: { $0 != "0" }),
              let exponent = parts.count == 2 ? Int(parts[1]) : 0 else { throw StoreError.invalidRecord }
        let fraction = parts[0].split(separator: ".").dropFirst().first?.count ?? 0
        let significant = digits[first...last]
        let trailing = digits.distance(from: last, to: digits.endIndex) - 1
        // Move the decimal point past the last significant digit. Any remaining
        // exponent must append zeros and still fit in at most 19 decimal digits.
        let scale = fraction - trailing
        guard significant.count <= 19, (scale...scale + 19 - significant.count).contains(exponent),
              let result = Int64(significant + String(repeating: "0", count: exponent - scale)) else {
            throw StoreError.invalidRecord
        }
        return result
    }
}

struct JSONParser {
    private let units: [UInt16]
    private var index = 0

    static func parse(_ text: String) throws -> JSONValue {
        var parser = JSONParser(units: Array(text.utf16))
        let value = try parser.value(depth: 0)
        parser.skipSpace()
        guard parser.index == parser.units.count else { throw StoreError.invalidRecord }
        return value
    }

    private mutating func skipSpace() {
        while index < units.count, [0x20, 0x09, 0x0A, 0x0D].contains(units[index]) { index += 1 }
    }

    private mutating func consume(_ character: Unicode.Scalar) -> Bool {
        guard index < units.count, units[index] == character.value else { return false }
        index += 1
        return true
    }

    private mutating func delimiter(_ character: Unicode.Scalar) -> Bool {
        skipSpace()
        return consume(character)
    }

    private mutating func consume(word: String) -> Bool {
        guard units[index...].starts(with: word.utf16) else { return false }
        index += word.utf16.count
        return true
    }

    private mutating func value(depth: Int) throws -> JSONValue {
        // Records are a few levels deep. Much deeper input would overflow the actor's stack.
        guard depth <= 128 else { throw StoreError.invalidRecord }
        skipSpace()
        if consume("{") {
            var object: [[UInt16]: JSONValue] = [:]
            if delimiter("}") { return .object(object) }
            repeat {
                guard delimiter("\"") else { throw StoreError.invalidRecord }
                let key = try string()
                guard object[key] == nil, delimiter(":") else { throw StoreError.invalidRecord }
                object[key] = try value(depth: depth + 1)
            } while delimiter(",")
            guard delimiter("}") else { throw StoreError.invalidRecord }
            return .object(object)
        }
        if consume("[") {
            var array: [JSONValue] = []
            if delimiter("]") { return .array(array) }
            repeat { array.append(try value(depth: depth + 1)) } while delimiter(",")
            guard delimiter("]") else { throw StoreError.invalidRecord }
            return .array(array)
        }
        if consume("\"") { return .string(try string()) }
        if consume(word: "null") { return .null }
        if consume(word: "true") { return .bool(true) }
        if consume(word: "false") { return .bool(false) }
        return .number(try number())
    }

    private mutating func digits() throws {
        let start = index
        while index < units.count, (48...57).contains(units[index]) { index += 1 }
        guard index > start else { throw StoreError.invalidRecord }
    }

    private mutating func number() throws -> JSONNumber {
        let start = index
        _ = consume("-")
        if !consume("0") { try digits() }
        if consume(".") { try digits() }
        if consume("e") || consume("E") {
            _ = consume("-") || consume("+")
            try digits()
        }
        return try JSONNumber(String(decoding: units[start..<index], as: UTF16.self))
    }

    private mutating func string() throws -> [UInt16] {
        var result: [UInt16] = []
        while index < units.count {
            let unit = units[index]
            index += 1
            switch unit {
            case 0..<0x20: throw StoreError.invalidRecord
            case 0x22: return result
            case 0x5C: result.append(try escape())
            default: result.append(unit)
            }
        }
        throw StoreError.invalidRecord
    }

    private mutating func escape() throws -> UInt16 {
        guard index < units.count else { throw StoreError.invalidRecord }
        guard let escaped = Unicode.Scalar(units[index]) else { throw StoreError.invalidRecord }
        index += 1
        switch escaped {
        case "\"", "/", "\\": return UInt16(escaped.value)
        case "b": return 8
        case "f": return 12
        case "n": return 10
        case "r": return 13
        case "t": return 9
        case "u":
            var unit: UInt16 = 0
            for _ in 0..<4 {
                guard index < units.count else { throw StoreError.invalidRecord }
                let digit = units[index]
                index += 1
                unit <<= 4
                switch digit {
                case 48...57: unit |= digit - 48
                case 65...70: unit |= digit - 55
                case 97...102: unit |= digit - 87
                default: throw StoreError.invalidRecord
                }
            }
            return unit
        default: throw StoreError.invalidRecord
        }
    }
}
