import SwiftUI
import UniformTypeIdentifiers
import WorkoutDomain
import WorkoutStore

/// Excel program import (web src/import/sheetProgram.ts): one tab per day.
enum ProgramSheet {
    static let type = UTType("org.openxmlformats.spreadsheetml.sheet") ?? .spreadsheet

    static func isSpreadsheet(_ url: URL) -> Bool {
        if url.pathExtension.lowercased() == "xlsx" { return true }
        let kind = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        return kind?.conforms(to: type) == true
    }

    static func message(_ error: SheetImportError) -> String {
        switch error {
        case .notSpreadsheet: "Choose an Excel workbook (.xlsx) or a liftlog program file."
        case .damaged: "The spreadsheet is damaged or incomplete. Save it again in Excel and choose the new copy."
        case .unsupported:
            "This spreadsheet is protected or uses a format this iPhone can’t read. Save an unprotected .xlsx copy and try again."
        case .tooLarge:
            "The spreadsheet is too large. Keep it to 200 tabs of up to 2,000 rows and 256 columns."
        case .invalidCell: "A cell reference in the spreadsheet is invalid. Save it again in Excel and choose the new copy."
        case .empty: "The spreadsheet has no tabs."
        case .invalidContents:
            "Some values can’t become a program, such as more than 50 sets, weeks past 104 or very long names. Nothing was imported."
        }
    }
}

private extension SheetTab.Kind {
    var label: String {
        switch self {
        case .strength: "Sets and reps"
        case .circuit: "Circuit"
        case .notes: "Notes only"
        }
    }
}

/// How each tab was read, shown under the counts while reviewing.
struct ProgramSheetTabs: View {
    let tabs: [SheetTab]

    @Environment(\.workoutTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: tab.tab).font(.headline)
                    Text(verbatim: detail(tab)).font(.subheadline).foregroundStyle(theme.dim)
                }
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("sheet.tab.\(index)")
            }
            Text("Each tab becomes a day. Every planned set gets a log: sets with a result are logged and the rest are skipped, so past weeks read as finished. The sheet has no dates, so each day gets an estimated one.")
                .font(.footnote).foregroundStyle(theme.dim)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func detail(_ tab: SheetTab) -> String {
        var parts = ["Day “\(tab.day)”", tab.kind.label]
        if tab.kind != .notes {
            parts.append(tab.exercises == 1 ? "1 exercise" : "\(tab.exercises) exercises")
            parts.append("\(tab.loggedSets) logged, \(tab.skippedSets) skipped")
        }
        return parts.joined(separator: " · ")
    }
}

#if DEBUG
/// -sheetProgramFile: a synthetic two-day training sheet.
/// -damagedSheet: the same file with one byte changed, so its checksum fails.
enum ProgramSheetTestFile {
    static func write(in directory: URL) throws -> URL? {
        let flags = ProcessInfo.processInfo.arguments
        guard flags.contains("-sheetProgramFile") || flags.contains("-damagedSheet") else { return nil }
        var data = archive(parts)
        if flags.contains("-damagedSheet") {
            // Inside the first part's bytes: the local header is 30 bytes plus the name.
            let index = 30 + parts[0].name.utf8.count + 8
            data[index] ^= 0xFF
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "Training block.xlsx")
        try data.write(to: file, options: .atomic)
        return file
    }

    private static func sheet(_ cells: [(String, String)]) -> Data {
        let body = cells.map { ref, value in
            if Double(value) != nil { return "<c r=\"\(ref)\"><v>\(value)</v></c>" }
            return "<c r=\"\(ref)\" t=\"inlineStr\"><is><t>\(value)</t></is></c>"
        }.joined()
        return Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>\
            <row r="1">\(body)</row></sheetData></worksheet>
            """.utf8)
    }

    private static var parts: [(name: String, data: Data)] {
        let workbook = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
            xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\
            <sheet name="Lower (Mon)" sheetId="1" r:id="rId1"/><sheet name="Cardio (Thu)" sheetId="2" r:id="rId2"/>\
            </sheets></workbook>
            """
        let rels = """
            <?xml version="1.0" encoding="UTF-8"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
            <Relationship Id="rId1" Target="worksheets/sheet1.xml"/>\
            <Relationship Id="rId2" Target="/xl/worksheets/sheet2.xml"/></Relationships>
            """
        let lower = sheet([
            ("D1", "week 1"), ("H1", "week 2"),
            ("D3", "set"), ("E3", "goal"), ("F3", "actual"), ("G3", "reps"),
            ("H3", "set"), ("I3", "goal"), ("J3", "actual"), ("K3", "reps"),
            ("A4", "Goblet Squat"), ("B4", "2"), ("C4", "8-12"),
            ("D4", "1"), ("E4", "30"), ("F4", "35"), ("G4", "12"), ("H4", "1"), ("I4", "35"),
            ("D5", "2"), ("E5", "30"), ("F5", "35"), ("G5", "10"), ("H5", "2"), ("I5", "35"),
        ])
        let cardio = sheet([
            ("C1", "week 1"), ("C2", "move"), ("D2", "rest"),
            ("B3", "Jumping jacks"), ("C3", "30s"), ("D3", "15s"),
            ("C4", "repeat x2"),
        ])
        return [
            ("xl/workbook.xml", Data(workbook.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(rels.utf8)),
            ("xl/worksheets/sheet1.xml", lower),
            ("xl/worksheets/sheet2.xml", cardio),
        ]
    }

    /// A stored (uncompressed) zip archive.
    private static func archive(_ parts: [(name: String, data: Data)]) -> Data {
        var out = Data(), directory = Data()
        func u16(_ value: Int, _ data: inout Data) {
            data.append(UInt8(value & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
        }
        func u32(_ value: UInt32, _ data: inout Data) {
            for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8((value >> UInt32(shift)) & 0xFF)) }
        }
        for part in parts {
            let name = Data(part.name.utf8)
            let crc = ZipCRC32.checksum(part.data)
            let offset = UInt32(out.count)
            u32(0x0403_4b50, &out)
            u16(20, &out); u16(0x800, &out); u16(0, &out); u16(0, &out); u16(0x21, &out)
            u32(crc, &out); u32(UInt32(part.data.count), &out); u32(UInt32(part.data.count), &out)
            u16(name.count, &out); u16(0, &out)
            out.append(name)
            out.append(part.data)

            u32(0x0201_4b50, &directory)
            u16(20, &directory); u16(20, &directory); u16(0x800, &directory); u16(0, &directory)
            u16(0, &directory); u16(0x21, &directory)
            u32(crc, &directory); u32(UInt32(part.data.count), &directory); u32(UInt32(part.data.count), &directory)
            u16(name.count, &directory); u16(0, &directory); u16(0, &directory); u16(0, &directory); u16(0, &directory)
            u32(0, &directory); u32(offset, &directory)
            directory.append(name)
        }
        let start = UInt32(out.count)
        out.append(directory)
        u32(0x0605_4b50, &out)
        u16(0, &out); u16(0, &out); u16(parts.count, &out); u16(parts.count, &out)
        u32(UInt32(directory.count), &out); u32(start, &out); u16(0, &out)
        return out
    }
}
#endif
