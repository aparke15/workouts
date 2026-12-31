import Foundation
import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

/// Native file formats and account settings against the web cases written by
/// scripts/ios-library/files-settings.test.ts (synthetic data only).
final class FilesSettingsTests: XCTestCase {
    private func cases() throws -> RecordValue {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "files-settings", withExtension: "json"))
        return try RecordValue(json: Data(contentsOf: url))
    }

    private func bytes(_ base64: RecordValue) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(base64.text)))
    }

    private func webSheets(_ value: RecordValue) throws -> [Sheet] {
        try XCTUnwrap(value.elements).map { sheet in
            let rows = try XCTUnwrap(sheet["rows"].elements).map { row in
                try XCTUnwrap(row.elements).map { cell -> SheetCell? in
                    switch cell {
                    case .null: return nil
                    case .stringUnits: return .text(try XCTUnwrap(cell.text))
                    default: return .number(try XCTUnwrap(cell.number))
                    }
                }
            }
            return Sheet(name: try XCTUnwrap(sheet["name"].text), rows: rows)
        }
    }

    private final class Numbered: IDSource, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func nextID() -> String {
            lock.withLock {
                count += 1
                return "id\(count)"
            }
        }
    }

    // MARK: spreadsheets

    func testReaderMatchesWebCellsForEveryCellType() throws {
        let sheet = try cases()["sheet"]
        let read = try SpreadsheetReader.read(bytes(sheet["xlsx"]))
        let expected = try webSheets(sheet["sheets"])
        XCTAssertEqual(read.map(\.name), ["Strength X (Monday-ish)", "Cardio Y (Thursday-ish)", "Notes & Odds", "(Empty)"])
        XCTAssertEqual(read.count, expected.count)
        for (native, web) in zip(read, expected) {
            XCTAssertEqual(native.name, web.name)
            XCTAssertEqual(native.rows.count, web.rows.count, native.name)
            for (r, (a, b)) in zip(native.rows, web.rows).enumerated() {
                XCTAssertEqual(a, b, "\(native.name) row \(r)")
            }
        }
        // The missing worksheet reads as an empty tab, as on web.
        XCTAssertEqual(read.last?.rows, [])
    }

    func testConverterMatchesWebProgram() throws {
        let sheet = try cases()["sheet"]
        let now = try XCTUnwrap(sheet["now"].number)
        let converted = try SheetProgram.convert(webSheets(sheet["sheets"]), name: try XCTUnwrap(sheet["name"].text),
                                                 now: Int64(now), ids: Numbered())
        let web = sheet["program"]
        for key in ["format", "version", "exportedAt", "program"] {
            XCTAssertEqual(converted.file[key], web[key], key)
        }
        for key in ["days", "exercises", "setPlans", "setLogs"] {
            let native = try XCTUnwrap(converted.file[key].elements), expected = try XCTUnwrap(web[key].elements)
            XCTAssertEqual(native.count, expected.count, key)
            for (a, b) in zip(native, expected) { XCTAssertEqual(a, b, "\(key) \(b.id)") }
        }
        XCTAssertEqual(converted.file, web)
        XCTAssertEqual(converted.tabs.map(\.kind), [.strength, .circuit, .notes, .notes])
        XCTAssertEqual(converted.tabs.map(\.day), ["strength x", "cardio y", "notes & odds", "(empty)"])
        let total = converted.tabs.reduce(0) { $0 + $1.loggedSets + $1.skippedSets }
        XCTAssertEqual(total, web["setLogs"].elements?.count)
    }

    func testReaderAndConverterTogetherMatchWeb() throws {
        let sheet = try cases()["sheet"]
        let read = try SpreadsheetReader.read(bytes(sheet["xlsx"]))
        let converted = try SheetProgram.convert(read, name: "Synthetic block",
                                                 now: Int64(try XCTUnwrap(sheet["now"].number)), ids: Numbered())
        XCTAssertEqual(converted.file, sheet["program"])
    }

    func testRejectedFiles() throws {
        let rejected = try cases()["sheet"]["rejected"]
        let expected: [(String, SheetImportError)] = [
            ("notZip", .notSpreadsheet), ("noWorkbook", .notSpreadsheet), ("badReference", .invalidCell),
        ]
        for (key, error) in expected {
            XCTAssertThrowsError(try SpreadsheetReader.read(bytes(rejected[key])), key) {
                XCTAssertEqual($0 as? SheetImportError, error, key)
            }
        }
    }

    func testDamagedEncryptedAndTruncatedArchives() throws {
        let original = try bytes(cases()["sheet"]["xlsx"])
        // The second worksheet is stored, so its XML is visible in the archive.
        var damaged = original
        let stored = try XCTUnwrap(damaged.range(of: Data("<sheetData>".utf8)))
        damaged[stored.upperBound + 2] ^= 0x20
        XCTAssertThrowsError(try SpreadsheetReader.read(damaged)) {
            XCTAssertEqual($0 as? SheetImportError, .damaged)
        }

        var encrypted = original
        let directory = try XCTUnwrap(encrypted.range(of: Data([0x50, 0x4b, 0x01, 0x02])))
        encrypted[directory.lowerBound + 8] |= 1
        XCTAssertThrowsError(try SpreadsheetReader.read(encrypted)) {
            XCTAssertEqual($0 as? SheetImportError, .unsupported)
        }

        XCTAssertThrowsError(try SpreadsheetReader.read(original.prefix(original.count - 30))) {
            XCTAssertEqual($0 as? SheetImportError, .notSpreadsheet)
        }
        XCTAssertThrowsError(try SpreadsheetReader.read(Data())) {
            XCTAssertEqual($0 as? SheetImportError, .notSpreadsheet)
        }
    }

    func testDocumentTypesAndOversizedGridsAreRefused() throws {
        func workbook(_ sheet: String, workbook: String? = nil) -> Data {
            StoredZip.make([
                ("xl/workbook.xml", workbook ?? #"<workbook xmlns:r="r"><sheets><sheet name="A" r:id="rId1"/></sheets></workbook>"#),
                ("xl/_rels/workbook.xml.rels", #"<Relationships><Relationship Id="rId1" Target="worksheets/a.xml"/></Relationships>"#),
                ("xl/worksheets/a.xml", sheet),
            ])
        }
        let entity = #"<?xml version="1.0"?><!DOCTYPE w [<!ENTITY a "aaaa">]><worksheet><c r="A1" t="str"><v>&a;</v></c></worksheet>"#
        let cases: [(Data, SheetImportError)] = [
            (workbook(entity), .unsupported),
            (workbook("<worksheet>", workbook: "<!DOCTYPE workbook><workbook/>"), .unsupported),
            (workbook(#"<worksheet><c r="A2001"><v>1</v></c></worksheet>"#), .tooLarge),
            (workbook(#"<worksheet><c r="IW1"><v>1</v></c></worksheet>"#), .tooLarge),
            (workbook(#"<worksheet><c r="A1"><v>1</v></worksheet>"#), .damaged),
        ]
        for (data, error) in cases {
            XCTAssertThrowsError(try SpreadsheetReader.read(data)) { XCTAssertEqual($0 as? SheetImportError, error) }
        }
        // Empty cells far away are dropped before the limits apply, as on web.
        let sparse = try SpreadsheetReader.read(workbook(
            #"<worksheet><c r="A1"><v>7</v></c><c r="ZZ9999"/><c r="B2" t="s"><v>3</v></c></worksheet>"#))
        XCTAssertEqual(sparse.first?.rows, [[.number(7)]])
        XCTAssertEqual(try SpreadsheetReader.read(workbook("")).first?.rows, [])
    }

    func testWorkbookCountsRepeatedSharedStringsAcrossTabs() throws {
        let rows = (1...1200).map { #"<c r="A\#($0)" t="s"><v>0</v></c>"# }.joined()
        let shared = String(repeating: "a", count: 30_000)
        let file = StoredZip.make([
            ("xl/workbook.xml", #"<workbook xmlns:r="r"><sheets><sheet name="A" r:id="r1"/><sheet name="B" r:id="r1"/></sheets></workbook>"#),
            ("xl/_rels/workbook.xml.rels", #"<Relationships><Relationship Id="r1" Target="worksheets/a.xml"/></Relationships>"#),
            ("xl/sharedStrings.xml", "<sst><si><t>\(shared)</t></si></sst>"),
            ("xl/worksheets/a.xml", "<worksheet>\(rows)</worksheet>"),
        ])
        XCTAssertThrowsError(try SpreadsheetReader.read(file)) {
            XCTAssertEqual($0 as? SheetImportError, .tooLarge)
        }
    }

    func testConverterBoundsExpandedRecordsAndNotesAcrossTheWorkbook() throws {
        var rows: [[SheetCell?]] = [[nil, .text("Week 1")], [nil, .text("Move")]]
        rows += Array(repeating: [.text("Jacks"), .number(30)], count: 500)
        rows.append([nil, .text("Repeat x50")])
        let circuit = Sheet(name: "Cardio", rows: rows)
        // Plans and logs alone fit exactly. The days and exercises would overflow.
        XCTAssertThrowsError(try SheetProgram.convert([circuit, circuit], name: "A", now: 1, ids: Numbered())) {
            XCTAssertEqual($0 as? SheetImportError, .tooLarge)
        }
        let notes = Sheet(name: "Notes", rows: [[.text(String(repeating: "a", count: Limits.notes - 1)), .text("b")]])
        XCTAssertThrowsError(try SheetProgram.convert([notes], name: "A", now: 1, ids: Numbered())) {
            XCTAssertEqual($0 as? SheetImportError, .invalidContents)
        }
    }

    func testWeeksMustBeDistinctAndRepresentableOnlyOnTrainingTabs() throws {
        for week in ["Week 0", "Week 01", "Week \(Limits.weeks + 1)"] {
            let header: [SheetCell?] = [nil, .text("Week 1"), nil, .text(week)]
            let tab = Sheet(name: "Cardio", rows: [
                header, [nil, .text("Move"), .text("Rest"), .text("Move")],
                [.text("Jacks"), .number(30), .number(10), .number(60)],
            ])
            XCTAssertThrowsError(try SheetProgram.convert([tab], name: "A", now: 1, ids: Numbered())) {
                XCTAssertEqual($0 as? SheetImportError, .invalidContents)
            }
            let notes = Sheet(name: "Notes", rows: [header])
            let converted = try SheetProgram.convert([notes], name: "A", now: 1, ids: Numbered())
            XCTAssertEqual(converted.tabs.first?.kind, .notes)
        }
    }

    func testConverterRefusesValuesNoProgramCanHold() throws {
        func cell(_ text: String?) -> SheetCell? {
            guard let text else { return nil }
            if let number = Double(text) { return .number(number) }
            return .text(text)
        }
        func cells(_ grid: [[String?]]) -> Sheet {
            Sheet(name: "Tab", rows: grid.map { row in row.map(cell) })
        }
        func strengthTab(sets: String) -> Sheet {
            cells([
                [nil, nil, nil, "week 1"],
                [nil, nil, nil, "set", "goal", "actual", "reps"],
                ["Squat", sets, nil, "1", "20", "20", "5"],
                [nil, nil, nil, "2", "20", "20", "5"],
                [nil, nil, nil, "3", "20", "20", "5"],
            ])
        }
        XCTAssertNoThrow(try SheetProgram.convert([strengthTab(sets: "2")], name: "A", now: 1, ids: Numbered()))
        XCTAssertThrowsError(try SheetProgram.convert([strengthTab(sets: "2.5")], name: "A", now: 1, ids: Numbered())) {
            XCTAssertEqual($0 as? SheetImportError, .invalidContents)
        }
        let circuit = cells([
            [nil, nil, "week 1"], [nil, nil, "move", "rest"], [nil, "Jacks", "30s", "15s"], [nil, nil, "repeat x51"],
        ])
        XCTAssertThrowsError(try SheetProgram.convert([circuit], name: "A", now: 1, ids: Numbered())) {
            XCTAssertEqual($0 as? SheetImportError, .invalidContents)
        }
        XCTAssertThrowsError(try SheetProgram.convert([], name: "A", now: 1, ids: Numbered())) {
            XCTAssertEqual($0 as? SheetImportError, .empty)
        }
    }

    func testProgramNamesAndNumbers() {
        XCTAssertEqual(SheetProgram.programName(fileName: "Winter block.XLSX"), "Winter block")
        XCTAssertEqual(SheetProgram.programName(fileName: "a.xlsx.json"), "a.xlsx.json")
        XCTAssertEqual(SheetProgram.programName(fileName: ".xlsx"), "")
        XCTAssertEqual(SheetFile.programName(String(repeating: "é", count: 300) + ".xlsx").utf16.count, 200)
        let strings: [(Double, String)] = [
            (1e21, "1e+21"), (1e20, "100000000000000000000"), (0.000001, "0.000001"), (1e-7, "1e-7"),
            (123456789012, "123456789012"), (1.5, "1.5"), (-0.0, "0"), (100, "100"), (0.1 + 0.2, "0.30000000000000004"),
            (-2.5, "-2.5"), (1.25e-10, "1.25e-10"), (.infinity, "Infinity"), (.nan, "NaN"), (5e-324, "5e-324"),
            (1.7976931348623157e308, "1.7976931348623157e+308"), (45.5, "45.5"), (9007199254740992, "9007199254740992"),
        ]
        for (value, text) in strings { XCTAssertEqual(JSNumber.string(value), text) }
        XCTAssertEqual(JSNumber.number(" 7 "), 7)
        XCTAssertEqual(JSNumber.number(""), 0)
        XCTAssertEqual(JSNumber.number("0x1F"), 31)
        XCTAssertEqual(JSNumber.number("-Infinity"), -.infinity)
        XCTAssertTrue(JSNumber.number("1e").isNaN)
        XCTAssertTrue(JSNumber.number("1,5").isNaN)
        XCTAssertEqual(JSNumber.number(".5"), 0.5)
        XCTAssertEqual(JSNumber.parseFloat("10 ea"), 10)
        XCTAssertEqual(JSNumber.parseFloat("  1m"), 1)
        XCTAssertTrue(JSNumber.parseFloat("x").isNaN)
        XCTAssertEqual(ZipCRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
    }

    // MARK: CSV and marks

    func testSetsCSVMatchesWebAcrossZonesTiesAndFormulaText() throws {
        let csv = try cases()["csv"]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: try XCTUnwrap(csv["zone"].text)))
        let text = SetsCSV.make(programs: try XCTUnwrap(csv["programs"].elements), days: try XCTUnwrap(csv["days"].elements),
                                exercises: try XCTUnwrap(csv["exercises"].elements), logs: try XCTUnwrap(csv["logs"].elements),
                                calendar: calendar)
        XCTAssertEqual(text, csv["csv"].text)
        XCTAssertEqual(SetsCSV.fileName(at: 1_800_000_000_000), "workout-sets-2027-01-15.csv")
        XCTAssertEqual(SetsCSV.cell("=SUM(A1)"), "'=SUM(A1)")
        XCTAssertEqual(SetsCSV.cell(" x"), "\" x\"")
        XCTAssertEqual(SetsCSV.cell(.integer(-5)), "-5")
        XCTAssertEqual(SetsCSV.cell(nil), "")
    }

    func testCalendarMarkEmojiMatchesWeb() throws {
        let marks = try XCTUnwrap(try cases()["marks"].elements)
        XCTAssertEqual(marks.count, 25)
        for mark in marks {
            let emoji = try XCTUnwrap(mark["emoji"].text)
            XCTAssertEqual(CalendarMark.isEmoji(emoji), mark["valid"] == true, emoji)
        }
        for preset in CalendarMark.presets { XCTAssertTrue(CalendarMark.isEmoji(preset), preset) }
        for color in CalendarMark.colors {
            XCTAssertEqual(CalendarMark(CalendarMark.color(color).value), .color(color))
        }
        XCTAssertNil(CalendarMark(["kind": "color", "color": "beige"]))
        XCTAssertNil(CalendarMark(["kind": "emoji", "emoji": "ok"]))
        XCTAssertEqual(CalendarMark(["kind": "emoji", "emoji": "🔥"]), .emoji("🔥"))
    }
}

/// A stored zip archive for hand-written parts.
enum StoredZip {
    static func make(_ parts: [(String, String)]) -> Data {
        var out = Data(), directory = Data()
        func u16(_ v: Int, _ d: inout Data) { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: UInt32, _ d: inout Data) { for s in stride(from: 0, to: 32, by: 8) { d.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
        for (name, text) in parts {
            let n = Data(name.utf8), body = Data(text.utf8)
            let crc = ZipCRC32.checksum(body), offset = UInt32(out.count), size = UInt32(body.count)
            u32(0x0403_4b50, &out); u16(20, &out); u16(0, &out); u16(0, &out); u16(0, &out); u16(0, &out)
            u32(crc, &out); u32(size, &out); u32(size, &out); u16(n.count, &out); u16(0, &out)
            out.append(n); out.append(body)
            u32(0x0201_4b50, &directory); u16(20, &directory); u16(20, &directory); u16(0, &directory)
            u16(0, &directory); u16(0, &directory); u16(0, &directory)
            u32(crc, &directory); u32(size, &directory); u32(size, &directory)
            u16(n.count, &directory); u16(0, &directory); u16(0, &directory); u16(0, &directory); u16(0, &directory)
            u32(0, &directory); u32(offset, &directory); directory.append(n)
        }
        let start = UInt32(out.count)
        out.append(directory)
        u32(0x0605_4b50, &out); u16(0, &out); u16(0, &out); u16(parts.count, &out); u16(parts.count, &out)
        u32(UInt32(directory.count), &out); u32(start, &out); u16(0, &out)
        return out
    }
}

// MARK: SQLite

extension FilesSettingsTests {
    private func storeURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir.appending(path: "sheet.sqlite")
    }

    /// Two days in the sheet's layouts, inline strings only.
    private func trainingSheet(exercise: String = "Goblet Squat") -> Data {
        func sheet(_ cells: [(String, String)]) -> String {
            let body = cells.map { ref, value in
                Double(value) != nil
                    ? #"<c r="\#(ref)"><v>\#(value)</v></c>"#
                    : #"<c r="\#(ref)" t="inlineStr"><is><t>\#(value)</t></is></c>"#
            }.joined()
            return "<worksheet><sheetData><row r=\"1\">\(body)</row></sheetData></worksheet>"
        }
        return StoredZip.make([
            ("xl/workbook.xml", #"<workbook xmlns:r="r"><sheets><sheet name="Lower (Mon)" r:id="rId1"/><sheet name="Cardio (Thu)" r:id="rId2"/></sheets></workbook>"#),
            ("xl/_rels/workbook.xml.rels", #"<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Target="/xl/worksheets/sheet2.xml"/></Relationships>"#),
            ("xl/worksheets/sheet1.xml", sheet([
                ("D1", "week 1"), ("H1", "week 2"),
                ("D3", "set"), ("E3", "goal"), ("F3", "actual"), ("G3", "reps"),
                ("H3", "set"), ("I3", "goal"), ("J3", "actual"), ("K3", "reps"),
                ("A4", exercise), ("B4", "2"), ("C4", "8-12"),
                ("D4", "1"), ("E4", "30"), ("F4", "35"), ("G4", "12"), ("H4", "1"), ("I4", "35"),
                ("D5", "2"), ("E5", "30"), ("F5", "35"), ("G5", "10"), ("H5", "2"), ("I5", "35"),
            ])),
            ("xl/worksheets/sheet2.xml", sheet([
                ("C1", "week 1"), ("C2", "move"), ("D2", "rest"),
                ("B3", "Jumping jacks"), ("C3", "30s"), ("D3", "15s"), ("C4", "repeat x2"),
            ])),
        ])
    }

    func testSheetImportReviewsFirstThenImportsOnceAndReopens() async throws {
        let url = try storeURL()
        let store = try WorkoutStore(url: url)
        let at: Int64 = 1_800_000_000_000
        let preview = try await store.previewSheetImport(trainingSheet(), fileName: "Winter block.xlsx", in: .local, at: at)
        XCTAssertEqual(preview.program.name, "Winter block")
        XCTAssertEqual(preview.program.disposition, .inactive)
        XCTAssertEqual(preview.tabs.map(\.kind), [.strength, .circuit])
        XCTAssertEqual(preview.tabs.map(\.day), ["lower", "cardio"])
        XCTAssertEqual(preview.loggedSets, 2)
        XCTAssertEqual(preview.skippedSets, 4)
        XCTAssertEqual(preview.program.count(.days), 2)
        XCTAssertEqual(preview.program.count(.exercises), 2)
        XCTAssertEqual(preview.program.count(.setPlans), 6)
        XCTAssertEqual(preview.program.count(.setLogs), 6)
        // Reviewing saves nothing.
        let before = try await store.programFiles(in: .local)
        XCTAssertTrue(before.isEmpty)

        let result = try await store.confirmProgramImport(preview.program, TrainingWrite(at: at, ids: Counter(offset: 0)))
        do {
            _ = try await store.confirmProgramImport(preview.program, TrainingWrite(at: at, ids: Counter(offset: 500)))
            XCTFail("A preview imports once")
        } catch {
            XCTAssertEqual(error as? PhoneBackupError, .stalePreview)
        }

        let reopened = try WorkoutStore(url: url)
        let entries = try await reopened.programFiles(in: .local)
        XCTAssertEqual(entries.map(\.id), [result.id])
        XCTAssertEqual(entries.first?.name, "Winter block")
        XCTAssertEqual(entries.first?.status, .program(.inactive))
        let exported = try RecordValue(json: await reopened.exportProgram(try XCTUnwrap(entries.first), at: at))
        let logs = try XCTUnwrap(exported["setLogs"].elements)
        XCTAssertEqual(logs.filter { $0["done"] == true }.count, 2)
        XCTAssertEqual(logs.filter { $0["done"] == false }.count, 4)
        XCTAssertEqual(exported["program"]["notes"], "imported from spreadsheet")

        try await reopened.command(in: .local) { tx in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
            let csv = try XCTUnwrap(try tx.exportSets(calendar: calendar))
            let lines = csv.components(separatedBy: "\r\n")
            XCTAssertEqual(lines.first, SetsCSV.header.joined(separator: ","))
            XCTAssertEqual(lines.count, 8)
            XCTAssertEqual(lines.last, "")
            XCTAssertEqual(lines.filter { $0.hasSuffix(",yes,,") }.count, 4)
            XCTAssertTrue(lines.contains { $0.contains(",Winter block,1,lower,goblet squat,35,lb,12,") })
        }
    }

    func testSheetImportRefusesValuesAndPlacesItCannotHold() async throws {
        let store = try WorkoutStore(url: storeURL())
        let long = String(repeating: "x", count: 201)
        do {
            _ = try await store.previewSheetImport(trainingSheet(exercise: long), fileName: "a.xlsx", in: .local, at: 1)
            XCTFail("An overlong name can't be imported")
        } catch {
            XCTAssertEqual(error as? SheetImportError, .invalidContents)
        }
        do {
            _ = try await store.previewSheetImport(Data("date,weight\n".utf8), fileName: "a.xlsx", in: .local, at: 1)
            XCTFail("Not a workbook")
        } catch {
            XCTAssertEqual(error as? SheetImportError, .notSpreadsheet)
        }
        // An account that shows no space yet has nowhere to put a program.
        let at: Int64 = 1_750_000_000_000
        let empty = try await store.switchShownSpace(owner: .account("sam"), id: ShownSpace.local.id)
        do {
            _ = try await store.previewSheetImport(trainingSheet(), fileName: "a.xlsx", in: empty, at: at)
            XCTFail("Imported without a space")
        } catch {
            XCTAssertEqual(error as? PhoneBackupError, .unsupportedDestination)
        }
        // A signed-in space takes one, and only there.
        let shared = try await store.switchShownSpace(owner: .account("sam"), id: "personal")
        let preview = try await store.previewSheetImport(trainingSheet(), fileName: "a.xlsx", in: shared, at: at)
        XCTAssertEqual(preview.program.destination, shared)
    }
}
