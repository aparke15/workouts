import Compression
import Foundation
import WorkoutDomain

/// CRC-32 (IEEE), the checksum every zip entry carries.
public enum ZipCRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum(_ bytes: some Sequence<UInt8>) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}

/// Reads the cell values of an .xlsx workbook the way src/import/xlsx.ts
/// readXlsx does: cached formula results, no styles, one dense grid per tab.
/// Unlike the browser, the phone never trusts the archive: every size,
/// checksum and count is bounded before anything is inflated or parsed.
public enum SpreadsheetReader {
    public static let maxEntries = 4096
    public static let maxPartBytes = 32 << 20
    public static let maxReadBytes = 64 << 20
    public static let maxSheets = 200
    public static let maxRows = 2000
    public static let maxColumns = 256
    public static let maxCells = 1_000_000

    public static func read(_ data: Data) throws -> [Sheet] {
        guard data.count <= BackupRules.maxFileBytes else { throw SheetImportError.tooLarge }
        var archive = try ZipArchive(Array(data))
        guard let workbook = try archive.part("xl/workbook.xml") else { throw SheetImportError.notSpreadsheet }
        let shared = try archive.part("xl/sharedStrings.xml").map(SharedStringsParser.parse) ?? []
        var rels = [String: String]()
        for (id, target) in try archive.part("xl/_rels/workbook.xml.rels").map(RelationshipsParser.parse) ?? [] {
            rels[id] = target
        }
        let tabs = try WorkbookParser.parse(workbook)
        guard tabs.count <= maxSheets else { throw SheetImportError.tooLarge }

        var cells = 0
        var remainingText = maxReadBytes
        var parsed = [String: [[SheetCell?]]]()
        var sheets = [Sheet]()
        for tab in tabs {
            try Task.checkCancellation()
            let target = (rels[tab.relationship] ?? "").replacing(/^\/?xl\//, with: "")
            let path = "xl/" + target
            let rows: [[SheetCell?]]
            if let done = parsed[path] {
                rows = done
            } else {
                rows = try archive.part(path).map { try SheetParser.grid($0, shared: shared) } ?? []
                parsed[path] = rows
            }
            cells += rows.count * (rows.first?.count ?? 0)
            guard cells <= maxCells else { throw SheetImportError.tooLarge }
            // A shared string may be referenced from many cells or tabs.
            // Bound the text the converter will actually trim and parse.
            for row in rows {
                for case .text(let value)? in row {
                    remainingText -= value.utf8.count
                    guard remainingText >= 0 else { throw SheetImportError.tooLarge }
                }
            }
            sheets.append(Sheet(name: tab.name, rows: rows))
        }
        return sheets
    }
}

// MARK: zip

private struct ZipEntry {
    let method: UInt16
    let crc: UInt32
    let compressedSize: Int
    let size: Int
    let localOffset: Int
}

private struct ZipArchive {
    private let bytes: [UInt8]
    private let directoryStart: Int
    private var entries = [String: ZipEntry]()
    private var readBytes = 0

    init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        // The end of central directory record: 22 bytes plus a comment of up to 64 KiB.
        guard bytes.count >= 22 else { throw SheetImportError.notSpreadsheet }
        var found: Int?
        var p = bytes.count - 22
        let lowest = max(0, bytes.count - 22 - 0xFFFF)
        while p >= lowest {
            if Self.u32(bytes, p) == 0x0605_4b50 {
                found = p
                break
            }
            p -= 1
        }
        guard let end = found else { throw SheetImportError.notSpreadsheet }
        let disk = Self.u16(bytes, end + 4), directoryDisk = Self.u16(bytes, end + 6)
        let onDisk = Self.u16(bytes, end + 8), total = Self.u16(bytes, end + 10)
        let directorySize = Self.u32(bytes, end + 12), directoryOffset = Self.u32(bytes, end + 16)
        guard total != 0xFFFF, directorySize != 0xFFFF_FFFF, directoryOffset != 0xFFFF_FFFF
        else { throw SheetImportError.unsupported }
        guard disk == 0, directoryDisk == 0, onDisk == total else { throw SheetImportError.unsupported }
        guard Int(total) <= SpreadsheetReader.maxEntries else { throw SheetImportError.tooLarge }
        let start = Int(directoryOffset)
        guard start + Int(directorySize) <= end else { throw SheetImportError.damaged }
        directoryStart = start

        var q = start
        for _ in 0..<Int(total) {
            guard q + 46 <= end, Self.u32(bytes, q) == 0x0201_4b50 else { throw SheetImportError.damaged }
            let flags = Self.u16(bytes, q + 8), method = Self.u16(bytes, q + 10)
            let crc = Self.u32(bytes, q + 16)
            let compressed = Self.u32(bytes, q + 20), size = Self.u32(bytes, q + 24)
            let nameLength = Int(Self.u16(bytes, q + 28)), extraLength = Int(Self.u16(bytes, q + 30))
            let commentLength = Int(Self.u16(bytes, q + 32)), startDisk = Self.u16(bytes, q + 34)
            let offset = Self.u32(bytes, q + 42)
            let next = q + 46 + nameLength + extraLength + commentLength
            guard next <= end else { throw SheetImportError.damaged }
            guard flags & 1 == 0, method == 0 || method == 8, startDisk == 0,
                  compressed != 0xFFFF_FFFF, size != 0xFFFF_FFFF, offset != 0xFFFF_FFFF
            else { throw SheetImportError.unsupported }
            let nameBytes = bytes[(q + 46)..<(q + 46 + nameLength)]
            // Bit 11 marks UTF-8 names; others are read byte for byte, as fflate does.
            let name = flags & 0x800 != 0
                ? String(decoding: nameBytes, as: UTF8.self)
                : String(nameBytes.map { Character(Unicode.Scalar($0)) })
            let entry = ZipEntry(method: method, crc: crc, compressedSize: Int(compressed), size: Int(size),
                                 localOffset: Int(offset))
            guard entries.updateValue(entry, forKey: name) == nil else { throw SheetImportError.damaged }
            q = next
        }
    }

    /// The inflated, checksummed bytes of one part, or nil when the package has none.
    mutating func part(_ name: String) throws -> Data? {
        guard let entry = entries[name], !name.hasSuffix("/") else { return nil }
        guard entry.size <= SpreadsheetReader.maxPartBytes else { throw SheetImportError.tooLarge }
        readBytes += entry.size
        guard readBytes <= SpreadsheetReader.maxReadBytes else { throw SheetImportError.tooLarge }

        let header = entry.localOffset
        guard header + 30 <= directoryStart, Self.u32(bytes, header) == 0x0403_4b50 else {
            throw SheetImportError.damaged
        }
        let dataStart = header + 30 + Int(Self.u16(bytes, header + 26)) + Int(Self.u16(bytes, header + 28))
        let dataEnd = dataStart + entry.compressedSize
        guard dataEnd <= directoryStart else { throw SheetImportError.damaged }

        let out: [UInt8]
        if entry.method == 0 {
            guard entry.compressedSize == entry.size else { throw SheetImportError.damaged }
            out = Array(bytes[dataStart..<dataEnd])
        } else {
            out = try Self.inflate(bytes[dataStart..<dataEnd], size: entry.size)
        }
        guard ZipCRC32.checksum(out) == entry.crc else { throw SheetImportError.damaged }
        return Data(out)
    }

    /// Raw DEFLATE into a buffer one byte larger than the declared size, so
    /// any output past it shows the entry lied about its size.
    private static func inflate(_ source: ArraySlice<UInt8>, size: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: size + 1)
        let written = source.withUnsafeBufferPointer { src -> Int in
            out.withUnsafeMutableBufferPointer { dst -> Int in
                guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return -1 }
                return compression_decode_buffer(dstBase, dst.count, srcBase, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        if source.isEmpty && size == 0 { return [] }
        guard written == size else { throw SheetImportError.damaged }
        out.removeLast()
        return out
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 {
        guard i >= 0, i + 2 <= b.count else { return 0 }
        return UInt16(b[i]) | UInt16(b[i + 1]) << 8
    }

    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        guard i >= 0, i + 4 <= b.count else { return 0 }
        return UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}

// MARK: XML

/// XMLParser with no namespace processing, so element names keep their
/// prefixes as DOM getElementsByTagName sees them ("r:id" stays "r:id").
private class PartParser: NSObject, XMLParserDelegate {
    var failure: Error?

    final func run(_ data: Data) throws {
        // Excel writes UTF-8. Refuse any document type declaration: no entities, internal or external.
        if data.starts(with: [0xFE, 0xFF]) || data.starts(with: [0xFF, 0xFE]) { throw SheetImportError.unsupported }
        if data.range(of: Data("<!DOCTYPE".utf8)) != nil || data.range(of: Data("<!ENTITY".utf8)) != nil {
            throw SheetImportError.unsupported
        }
        // An empty part reads as no elements, like the browser's parser error document.
        guard data.contains(where: { $0 == UInt8(ascii: "<") }) else { return }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        let ok = parser.parse()
        if let failure { throw failure }
        guard ok else { throw SheetImportError.damaged }
    }

    final func fail(_ parser: XMLParser, _ error: Error) {
        if failure == nil { failure = error }
        parser.abortParsing()
    }

    // Subclasses override these. Declaring them here makes the overrides
    // the Objective-C methods XMLParser looks up.
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {}

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {}

    func parser(_ parser: XMLParser, foundCharacters string: String) {}

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        self.parser(parser, foundCharacters: String(decoding: CDATABlock, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { nil }
}

private final class WorkbookParser: PartParser {
    var tabs = [(name: String, relationship: String)]()

    static func parse(_ data: Data) throws -> [(name: String, relationship: String)] {
        let p = WorkbookParser()
        try p.run(data)
        return p.tabs
    }

    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                         qualifiedName: String?, attributes: [String: String] = [:]) {
        guard name == "sheet" else { return }
        tabs.append((attributes["name"] ?? "sheet", attributes["r:id"] ?? ""))
        if tabs.count > SpreadsheetReader.maxSheets { fail(parser, SheetImportError.tooLarge) }
    }
}

private final class RelationshipsParser: PartParser {
    var rels = [(String, String)]()

    static func parse(_ data: Data) throws -> [(String, String)] {
        let p = RelationshipsParser()
        try p.run(data)
        return p.rels
    }

    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                         qualifiedName: String?, attributes: [String: String] = [:]) {
        guard name == "Relationship" else { return }
        rels.append((attributes["Id"] ?? "", attributes["Target"] ?? ""))
        if rels.count > SpreadsheetReader.maxEntries { fail(parser, SheetImportError.tooLarge) }
    }
}

/// Each <si>: the text of every <t> inside it, rich text runs joined.
private final class SharedStringsParser: PartParser {
    var strings = [String]()
    private var item: String?
    private var depth = 0, textDepth = 0

    static func parse(_ data: Data) throws -> [String] {
        let p = SharedStringsParser()
        try p.run(data)
        return p.strings
    }

    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                         qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == "si" {
            depth += 1
            if depth == 1 { item = "" }
        } else if name == "t", item != nil {
            textDepth += 1
        }
    }

    override func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                         qualifiedName: String?) {
        if name == "si", depth > 0 {
            depth -= 1
            if depth == 0, let item {
                strings.append(item)
                self.item = nil
            }
        } else if name == "t", textDepth > 0 {
            textDepth -= 1
        }
    }

    override func parser(_ parser: XMLParser, foundCharacters string: String) {
        if textDepth > 0 { item? += string }
    }
}

/// Each <c>: its reference, its type, the first <v> and the first <is>.
private final class SheetParser: PartParser {
    private let shared: [String]
    private var cells = [Int: [Int: SheetCell]]()
    private var maxRow = -1, maxColumn = -1

    private var inCell = false
    private var ref: String?, type: String?
    private var value: String?, valueDepth = 0, valueDone = false
    private var inline: String?, inlineDepth = 0, inlineDone = false, textDepth = 0

    private init(shared: [String]) { self.shared = shared }

    static func grid(_ data: Data, shared: [String]) throws -> [[SheetCell?]] {
        let p = SheetParser(shared: shared)
        try p.run(data)
        guard p.maxRow >= 0 else { return [] }
        let width = p.maxColumn + 1
        guard (p.maxRow + 1) * width <= SpreadsheetReader.maxCells else { throw SheetImportError.tooLarge }
        return (0...p.maxRow).map { r in (0..<width).map { c in p.cells[r]?[c] } }
    }

    override func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                         qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == "c", !inCell {
            inCell = true
            ref = attributes["r"]
            type = attributes["t"]
            value = nil; valueDepth = 0; valueDone = false
            inline = nil; inlineDepth = 0; inlineDone = false; textDepth = 0
            return
        }
        guard inCell else { return }
        if name == "v" {
            if valueDepth > 0 {
                valueDepth += 1
            } else if !valueDone {
                valueDepth = 1
                value = ""
            }
        } else if name == "is" {
            if inlineDepth > 0 {
                inlineDepth += 1
            } else if !inlineDone {
                inlineDepth = 1
                inline = ""
            }
        } else if name == "t", inlineDepth > 0 {
            textDepth += 1
        }
    }

    override func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                         qualifiedName: String?) {
        guard inCell else { return }
        switch name {
        case "v" where valueDepth > 0:
            valueDepth -= 1
            if valueDepth == 0 { valueDone = true }
        case "is" where inlineDepth > 0:
            inlineDepth -= 1
            if inlineDepth == 0 { inlineDone = true }
        case "t" where textDepth > 0:
            textDepth -= 1
        case "c" where valueDepth == 0 && inlineDepth == 0:
            inCell = false
            do { try store() } catch { fail(parser, error) }
        default: break
        }
    }

    override func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inCell else { return }
        if valueDepth > 0 { value? += string }
        if textDepth > 0 { inline? += string }
    }

    /// readXlsx's `let value` branch, then the dense grid's limits.
    private func store() throws {
        guard let ref, !ref.isEmpty else { return }
        guard let match = ref.wholeMatch(of: /([A-Z]+)([0-9]+)/) else { throw SheetImportError.invalidCell }
        var column = 0
        for unit in match.output.1.utf8 {
            column = min(column * 26 + Int(unit) - 64, Int(Int32.max))
        }
        column -= 1
        let row = JSNumber.number(String(match.output.2)) - 1

        let cell: SheetCell?
        switch type {
        case "s":
            if let value {
                let index = JSNumber.number(value)
                let found = index.isFinite && index == index.rounded() && index >= 0 && index < Double(shared.count)
                cell = found ? .text(shared[Int(index)]) : nil
            } else {
                cell = nil
            }
        case "inlineStr": cell = .text(inline ?? "")
        case "str", "e": cell = value.map(SheetCell.text)
        case "b": cell = .text(value == "1" ? "TRUE" : "FALSE")
        default:
            if let value, !value.isEmpty { cell = .number(JSNumber.number(value)) } else { cell = nil }
        }
        guard let cell, cell != .text("") else { return }
        // A row 0 reference lands outside the browser's array, so it never shows.
        guard row >= 0 else { return }
        guard row < Double(SpreadsheetReader.maxRows), column < SpreadsheetReader.maxColumns else {
            throw SheetImportError.tooLarge
        }
        let r = Int(row)
        cells[r, default: [:]][column] = cell
        maxRow = max(maxRow, r)
        maxColumn = max(maxColumn, column)
    }
}
