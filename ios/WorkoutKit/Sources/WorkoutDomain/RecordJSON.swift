import Foundation

extension RecordValue {
    /// Decode the structure before any keyed Foundation container can merge
    /// distinct property names. As in #126, escaped UTF-16 stays intact even
    /// when an unknown key or value contains an unpaired surrogate.
    public init(json: Data) throws {
        guard let source = String(data: json, encoding: .utf8) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid UTF-8"))
        }
        var parser = RecordParser(units: Array(source.utf16))
        self = try parser.value(depth: 0)
        parser.skipSpace()
        guard parser.index == parser.units.count else { throw parser.invalid }
    }

    public func jsonData() throws -> Data {
        try jsonData(webNumbers: false)
    }

    // Web measures JSON.stringify after parsing every number as binary64.
    // Keep the original Int64 in storage and in the exported file.
    package func webRowByteCount() throws -> Int {
        try jsonData(webNumbers: true).count
    }

    private func jsonData(webNumbers: Bool) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        var data = Data()
        try write(to: &data, using: encoder, webNumbers: webNumbers)
        return data
    }

    private func write(to data: inout Data, using encoder: JSONEncoder, webNumbers: Bool) throws {
        switch self {
        case .null: data.append(contentsOf: "null".utf8)
        case .bool(let b): data.append(contentsOf: (b ? "true" : "false").utf8)
        case .integer(let n) where webNumbers && n.magnitude > 9_007_199_254_740_991:
            try RecordValue.fraction(Double(n)).write(to: &data, using: encoder, webNumbers: true)
        case .integer(let n): data.append(contentsOf: String(n).utf8)
        case .fraction(let n):
            // Web row limits count JSON.stringify bytes. In its fixed-point
            // range, 1e+20 alone needs 21 bytes. Expand the shortest spelling
            // rather than converting the binary value directly to Decimal.
            let token = try encoder.encode(n)
            if token.contains(UInt8(ascii: "e")), (1e-6..<1e21).contains(abs(n)),
               let decimal = Decimal(string: String(decoding: token, as: UTF8.self),
                                     locale: Locale(identifier: "en_US_POSIX")) {
                data.append(try encoder.encode(decimal))
            } else {
                data.append(token)
            }
        case .stringUnits(let s): try s.write(to: &data, using: encoder)
        case .array(let values):
            data.append(UInt8(ascii: "["))
            for (i, value) in values.enumerated() {
                if i > 0 { data.append(UInt8(ascii: ",")) }
                try value.write(to: &data, using: encoder, webNumbers: webNumbers)
            }
            data.append(UInt8(ascii: "]"))
        case .object(let fields):
            data.append(UInt8(ascii: "{"))
            for (i, key) in fields.keys.sorted().enumerated() {
                if i > 0 { data.append(UInt8(ascii: ",")) }
                try key.write(to: &data, using: encoder)
                data.append(UInt8(ascii: ":"))
                try fields[key]?.write(to: &data, using: encoder, webNumbers: webNumbers)
            }
            data.append(UInt8(ascii: "}"))
        }
    }
}

extension RecordKey {
    /// Escape only unpaired surrogate units. Valid pairs remain UTF-8 for
    /// the backup row byte limit, including in strings with a lone surrogate.
    fileprivate func write(to data: inout Data, using encoder: JSONEncoder) throws {
        if let string {
            data.append(try encoder.encode(string))
            return
        }
        data.append(UInt8(ascii: "\""))
        var start = 0
        var index = 0
        func appendSpan() throws {
            guard start < index else { return }
            let span = String(decoding: units[start..<index], as: UTF16.self)
            data.append(contentsOf: try encoder.encode(span).dropFirst().dropLast())
        }
        while index < units.count {
            let unit = units[index]
            if (0xd800...0xdbff).contains(unit), index + 1 < units.count, (0xdc00...0xdfff).contains(units[index + 1]) {
                index += 2
                continue
            }
            if (0xd800...0xdfff).contains(unit) {
                try appendSpan()
                data.append(contentsOf: String(format: "\\u%04x", unit).utf8)
                start = index + 1
            }
            index += 1
        }
        try appendSpan()
        data.append(UInt8(ascii: "\""))
    }
}

private struct RecordParser {
    let units: [UInt16]
    var index = 0
    private let decoder = JSONDecoder()

    var invalid: DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: "Invalid record JSON at UTF-16 offset \(index)"))
    }

    mutating func skipSpace() {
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

    mutating func value(depth: Int) throws -> RecordValue {
        // Records are a few levels deep. Much deeper input would overflow the stack.
        guard depth <= 128 else { throw invalid }
        try Task.checkCancellation()
        skipSpace()
        if consume("{") {
            var object = RecordValue.Fields()
            if delimiter("}") { return .object(object) }
            repeat {
                guard delimiter("\"") else { throw invalid }
                let key = RecordKey(utf16: try string())
                guard delimiter(":") else { throw invalid }
                object[key] = try value(depth: depth + 1)
            } while delimiter(",")
            guard delimiter("}") else { throw invalid }
            return .object(object)
        }
        if consume("[") {
            var array: [RecordValue] = []
            if delimiter("]") { return .array(array) }
            repeat { array.append(try value(depth: depth + 1)) } while delimiter(",")
            guard delimiter("]") else { throw invalid }
            return .array(array)
        }
        if consume("\"") { return .stringUnits(RecordKey(utf16: try string())) }
        if consume(word: "null") { return .null }
        if consume(word: "true") { return .bool(true) }
        if consume(word: "false") { return .bool(false) }
        let start = index
        while index < units.count, "-+0123456789.eE".utf16.contains(units[index]) {
            index += 1
        }
        guard index > start else { throw invalid }
        let token = Data(String(decoding: units[start..<index], as: UTF16.self).utf8)
        if let n = try? decoder.decode(Int64.self, from: token) { return .integer(n) }
        return .fraction(try decoder.decode(Double.self, from: token))
    }

    private mutating func string() throws -> [UInt16] {
        var result: [UInt16] = []
        while index < units.count {
            let unit = units[index]
            index += 1
            switch unit {
            case 0..<0x20: throw invalid
            case 0x22: return result
            case 0x5C: result.append(try escape())
            default: result.append(unit)
            }
        }
        throw invalid
    }

    private mutating func escape() throws -> UInt16 {
        guard index < units.count else { throw invalid }
        guard let escaped = Unicode.Scalar(units[index]) else { throw invalid }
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
                guard index < units.count else { throw invalid }
                let digit = units[index]
                index += 1
                unit <<= 4
                switch digit {
                case 48...57: unit |= digit - 48
                case 65...70: unit |= digit - 55
                case 97...102: unit |= digit - 87
                default: throw invalid
                }
            }
            return unit
        default: throw invalid
        }
    }
}
