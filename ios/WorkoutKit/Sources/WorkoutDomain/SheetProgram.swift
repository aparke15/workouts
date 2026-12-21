import Foundation

/// One spreadsheet cell value (src/import/xlsx.ts `Cell`). Empty cells are nil.
public enum SheetCell: Sendable, Hashable {
    case text(String)
    case number(Double)
}

/// One tab: a dense grid with every row the same width, as readXlsx returns it.
public struct Sheet: Sendable, Equatable {
    public let name: String
    public let rows: [[SheetCell?]]

    public init(name: String, rows: [[SheetCell?]]) {
        self.name = name
        self.rows = rows
    }
}

public enum SheetImportError: Error, Equatable {
    /// Not a zip archive, or no workbook inside it.
    case notSpreadsheet
    /// Truncated or inconsistent archive or XML.
    case damaged
    /// Encrypted, multi-disk, zip64, an unknown compression method or a DTD.
    case unsupported
    /// Over the phone's cell, part, set or tab limits.
    case tooLarge
    /// A cell reference outside the A1 form (the web throws "bad cell ref").
    case invalidCell
    /// No tabs at all.
    case empty
    /// A layout the converter can read but whose values no program can hold.
    case invalidContents
}

/// How one tab was read.
public struct SheetTab: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case strength, circuit, notes }
    public let tab: String
    public let day: String
    public let kind: Kind
    public let exercises: Int
    public let loggedSets: Int
    public let skippedSets: Int
}

public struct SheetProgramFile: Sendable {
    /// A liftlog v1 program file, the same shape the web imports.
    public let file: RecordValue
    public let tabs: [SheetTab]
}

/// Converts the "one tab per day" training spreadsheet into a program with
/// logs, following src/import/sheetProgram.ts step by step. The result goes
/// through the ordinary program file validation before anything is saved.
public enum SheetProgram {
    private static let dayMs = 86_400_000.0

    /// The web names the program after the file, without ".xlsx".
    public static func programName(fileName: String) -> String {
        guard let range = fileName.range(of: ".xlsx", options: [.caseInsensitive, .anchored, .backwards]) else {
            return fileName
        }
        return String(fileName[..<range.lowerBound])
    }

    // MARK: cells

    static func at(_ row: [SheetCell?], _ index: Int) -> SheetCell? {
        index >= 0 && index < row.count ? row[index] : nil
    }

    static func str(_ c: SheetCell?) -> String {
        switch c {
        case nil: ""
        case .text(let s)?: JSNumber.webTrimmed(s)
        case .number(let n)?: JSNumber.webTrimmed(JSNumber.string(n))
        }
    }

    static func lower(_ c: SheetCell?) -> String { str(c).lowercased() }

    /// 65 → 65, "10 ea" → 10, "30s" → 30, "1m" → 60, "x" or blank → nil.
    public static func num(_ c: SheetCell?) -> Double? {
        if case .number(let n)? = c { return n.isFinite ? n : nil }
        let s = str(c)
        if s.isEmpty || s.lowercased() == "x" { return nil }
        if let range = RepRange(s), !s.contains("-") { return range.minimum }
        let f = JSNumber.parseFloat(s)
        return f.isFinite ? f : nil
    }

    public static func day(fromSheet name: String) -> (name: String, type: String) {
        let clean = JSNumber.webTrimmed(
            name.replacing(/\(.*?\)/, with: "").replacing(/\s+/, with: " ")).lowercased()
        let type = name.range(of: "cardio", options: .caseInsensitive) == nil ? "strength" : "cardio"
        return (clean.isEmpty ? name.lowercased() : clean, type)
    }

    // MARK: parsing

    private struct WeekColumn {
        let week: Double
        let col: Int
    }

    private struct Header {
        let row: Int
        let weeks: [WeekColumn]
    }

    private struct Actual {
        var weight, reps, time: Double?
    }

    private struct Plan {
        let week: Double
        let setNumber: Int
        var goalWeight, goalReps, goalTime: Double?
        var actual: Actual?
    }

    private struct Parsed {
        var exercises: [(fields: RecordValue.Fields, plans: [Plan])] = []
        var notes: String?
        var maxWeek = 0.0
        var kind = SheetTab.Kind.notes
    }

    // A single circuit cell can expand into 50 plans and 50 logs. Apply
    // the backup limit across all tabs before allocating those rows.
    private struct RowBudget {
        var remaining = BackupRules.spaceRows

        mutating func reserve(_ count: Int) throws {
            guard count <= remaining else { throw SheetImportError.tooLarge }
            remaining -= count
        }
    }

    private static func findHeader(_ rows: [[SheetCell?]]) -> Header? {
        for (r, row) in rows.enumerated() {
            var weeks = [WeekColumn]()
            for (col, cell) in row.enumerated() {
                if let m = str(cell).wholeMatch(of: /week\s*([0-9]+)/.ignoresCase()) {
                    weeks.append(WeekColumn(week: JSNumber.number(String(m.output.1)), col: col))
                }
            }
            if !weeks.isEmpty { return Header(row: r, weeks: weeks) }
        }
        return nil
    }

    private static func strength(_ rows: [[SheetCell?]], _ header: Header, _ budget: inout RowBudget) throws -> Parsed? {
        guard let first = header.weeks.first,
              let subRow = rows.indices.first(where: { $0 > header.row && lower(at(rows[$0], first.col)) == "set" })
        else { return nil }
        let sub = rows[subRow]
        func find(_ col: Int, _ matches: (String) -> Bool) -> Int? {
            for i in 1...4 where matches(lower(at(sub, col + i))) { return col + i }
            return nil
        }
        let cols = header.weeks.map { w in
            (week: w.week, goal: find(w.col) { $0 == "goal" }, actual: find(w.col) { $0 == "actual" },
             reps: find(w.col) { $0.hasPrefix("rep") || $0.hasPrefix("time") })
        }
        var out = Parsed(maxWeek: header.weeks.map(\.week).max() ?? 0, kind: .strength)
        var r = subRow + 1
        while r < rows.count {
            try Task.checkCancellation()
            let row = rows[r]
            let name = str(at(row, 0))
            if name.isEmpty {
                r += 1
                continue
            }
            let declared = num(at(row, 1))
            let rangeText = str(at(row, 2))
            let range = rangeText.isEmpty ? "8-12" : rangeText
            // The block is this row plus the following unnamed rows that have
            // anything in them, capped at the declared set count.
            var end = r + 1
            while end < rows.count && str(at(rows[end], 0)).isEmpty && rows[end].contains(where: { $0 != nil }) {
                end += 1
            }
            let available = Double(end - r)
            let count = (declared ?? 0) > 0 ? min(declared!, available) : available
            // The web would carry a fractional count into the program; none can hold it.
            guard count == count.rounded(.down), count <= Double(Limits.sets),
                  name.utf16.count <= Limits.name, range.utf16.count <= 40 else {
                throw SheetImportError.invalidContents
            }
            try budget.reserve(1 + 2 * Int(count) * cols.count)
            let block = Array(rows[r..<(r + Int(count))])

            let hasWeight = block.contains { b in
                cols.contains { c in
                    (c.goal.map { (num(at(b, $0)) ?? 0) > 0 } ?? false)
                        || (c.actual.map { num(at(b, $0)) != nil } ?? false)
                }
            }
            let parsedRange = RepRange(range)
            let metric = hasWeight ? "weight_reps" : parsedRange?.seconds == true ? "time" : "reps_only"
            let top = parsedRange?.maximum

            var plans = [Plan]()
            for c in cols {
                for (i, b) in block.enumerated() {
                    let goalW = c.goal.flatMap { num(at(b, $0)) }
                    let actualW = c.actual.flatMap { num(at(b, $0)) }
                    let value = c.reps.flatMap { num(at(b, $0)) }
                    var plan = Plan(week: c.week, setNumber: i + 1)
                    switch metric {
                    case "weight_reps":
                        plan.goalWeight = (goalW ?? 0) > 0 ? goalW : actualW
                        plan.goalReps = top
                        if let value { plan.actual = Actual(weight: actualW ?? plan.goalWeight, reps: value) }
                    case "reps_only":
                        plan.goalReps = top
                        if let value { plan.actual = Actual(reps: value) }
                    default:
                        plan.goalTime = top
                        if let value { plan.actual = Actual(time: value) }
                    }
                    plans.append(plan)
                }
            }
            let firstWeight = plans.first { $0.week == first.week && $0.setNumber == 1 }?.goalWeight
            let weighted = metric == "weight_reps"
            let progression: RecordValue = weighted
                ? ["type": "double_progression", "increment": 5, "unit": "lb"]
                : ["type": "none", "increment": 0, "unit": "lb"]
            let rest: RecordValue = .integer(weighted ? 90 : 60)
            var fields: RecordValue.Fields = [
                "name": .string(name.lowercased()),
                "order": .integer(Int64(out.exercises.count)),
                "metric": .string(metric),
                "repRange": .string(range),
                "defaultSets": .numeric(count),
                "progression": progression,
                "restSeconds": rest,
                "weekSetCounts": .object([:]),
                "activeFromWeek": 1,
            ]
            if weighted, let firstWeight { fields["startWeight"] = .numeric(firstWeight) }
            out.exercises.append((fields: fields, plans: plans))
            r += Int(count)
        }
        return out.exercises.isEmpty ? nil : out
    }

    private static func circuit(_ rows: [[SheetCell?]], _ header: Header, _ budget: inout RowBudget) throws -> Parsed? {
        let sub = header.row + 1 < rows.count ? rows[header.row + 1] : []
        guard let first = header.weeks.first, lower(at(sub, first.col)) == "move" else { return nil }
        let nameCol = first.col - 1
        func isRepeat(_ cell: SheetCell?) -> Bool { str(cell).range(of: "repeat", options: .caseInsensitive) != nil }
        let repeatRow = rows.first { row in header.weeks.contains { isRepeat(at(row, $0.col)) } }
        func rounds(_ w: WeekColumn) -> Int {
            guard let row = repeatRow, let m = str(at(row, w.col)).firstMatch(of: /[0-9]+/) else { return 1 }
            return Int(m.output) ?? Int.max
        }

        var out = Parsed(maxWeek: header.weeks.map(\.week).max() ?? 0, kind: .circuit)
        var r = header.row + 2
        while r < rows.count {
            try Task.checkCancellation()
            defer { r += 1 }
            let row = rows[r]
            let name = str(at(row, nameCol))
            if name.isEmpty || header.weeks.contains(where: { isRepeat(at(row, $0.col)) }) { continue }
            var plans = [Plan]()
            var rest = 0.0
            var lastMove: Double?
            for w in header.weeks {
                guard let move = num(at(row, w.col)) else { continue }
                lastMove = move
                rest = num(at(row, w.col + 1)) ?? rest
                let n = rounds(w)
                guard n <= Limits.sets else { throw SheetImportError.invalidContents }
                try budget.reserve(2 * n)
                for s in stride(from: 1, through: n, by: 1) {
                    plans.append(Plan(week: w.week, setNumber: s, goalTime: move))
                }
            }
            guard !plans.isEmpty, let lastMove else { continue }
            try budget.reserve(1)
            let sets = header.weeks.map(rounds).max() ?? 1
            guard sets <= Limits.sets, name.utf16.count <= Limits.name else { throw SheetImportError.invalidContents }
            let fields: RecordValue.Fields = [
                "name": .string(name.lowercased()),
                "order": .integer(Int64(out.exercises.count)),
                "metric": "time",
                "repRange": .string(JSNumber.string(lastMove) + "s"),
                "defaultSets": .integer(Int64(sets)),
                "progression": ["type": "none", "increment": 0, "unit": "lb"],
                "restSeconds": .numeric(rest),
                "weekSetCounts": .object([:]),
                "activeFromWeek": .numeric(plans.map(\.week).min() ?? 1),
            ]
            out.exercises.append((fields: fields, plans: plans))
        }
        return out.exercises.isEmpty ? nil : out
    }

    private static func parse(_ sheet: Sheet, _ budget: inout RowBudget) throws -> Parsed {
        try Task.checkCancellation()
        if let header = findHeader(sheet.rows),
           let parsed = try circuit(sheet.rows, header, &budget) ?? strength(sheet.rows, header, &budget) {
            // Repeated weeks would rewrite two different sets to the same
            // destination slot. Headers on notes-only tabs are ordinary text.
            let weeks = header.weeks.map(\.week)
            guard weeks.allSatisfy({ $0 >= 1 && $0 <= Double(Limits.weeks) }),
                  Set(weeks).count == weeks.count else { throw SheetImportError.invalidContents }
            return parsed
        }
        var notes = ""
        var remaining = Limits.notes
        for row in sheet.rows {
            try Task.checkCancellation()
            for cell in row {
                let value = str(cell)
                guard !value.isEmpty else { continue }
                let separator = notes.isEmpty ? "" : " · "
                remaining -= separator.utf16.count + value.utf16.count
                guard remaining >= 0 else { throw SheetImportError.invalidContents }
                notes += separator + value
            }
        }
        return Parsed(notes: notes.lowercased())
    }

    // MARK: program

    /// sheetsToProgram: one day per tab. Every planned set gets a log, done
    /// when the sheet has a result and skipped otherwise, so each week reads
    /// as finished. The sheet has no dates: each log gets an approximate one.
    public static func convert(_ sheets: [Sheet], name: String, now: Int64,
                               ids: some IDSource) throws -> SheetProgramFile {
        guard !sheets.isEmpty else { throw SheetImportError.empty }
        var budget = RowBudget()
        try budget.reserve(1 + sheets.count) // Program and days.
        let parsed = try sheets.map { (sheet: $0, p: try parse($0, &budget)) }

        let weeks = max(1, parsed.map { $0.p.maxWeek }.max() ?? 0)
        let at = Double(now)
        func base(_ id: String) -> RecordValue.Fields {
            ["id": .string(id), "createdAt": .integer(now), "updatedAt": .integer(now)]
        }
        let programID = ids.nextID()
        var program = base(programID)
        program["name"] = .string(name)
        program["weeks"] = .numeric(weeks)
        program["notes"] = "imported from spreadsheet"
        program["isTemplate"] = false

        var days = [RecordValue](), exercises = [RecordValue](), plans = [RecordValue](), logs = [RecordValue]()
        var tabs = [SheetTab]()
        for (order, item) in parsed.enumerated() {
            let d = day(fromSheet: item.sheet.name)
            let dayID = ids.nextID()
            var dayRow = base(dayID)
            dayRow["programId"] = .string(programID)
            dayRow["name"] = .string(d.name)
            dayRow["type"] = .string(d.type)
            dayRow["order"] = .integer(Int64(order))
            if let notes = item.p.notes { dayRow["notes"] = .string(notes) }
            days.append(.object(dayRow))
            var logged = 0, skipped = 0
            for (fields, exercisePlans) in item.p.exercises {
                try Task.checkCancellation()
                let exerciseID = ids.nextID()
                var exercise = base(exerciseID)
                exercise.merge(fields) { _, new in new }
                exercise["programId"] = .string(programID)
                exercise["dayId"] = .string(dayID)
                exercises.append(.object(exercise))
                for pl in exercisePlans {
                    let planID = ids.nextID()
                    var plan = base(planID)
                    plan["programId"] = .string(programID)
                    plan["exerciseId"] = .string(exerciseID)
                    plan["week"] = .numeric(pl.week)
                    plan["setNumber"] = .integer(Int64(pl.setNumber))
                    plan["goalWeight"] = pl.goalWeight.map(RecordValue.numeric)
                    plan["goalReps"] = pl.goalReps.map(RecordValue.numeric)
                    plan["goalTime"] = pl.goalTime.map(RecordValue.numeric)
                    plans.append(.object(plan))
                    let date = at - (weeks - pl.week) * 7 * dayMs - Double(parsed.count - order) * dayMs
                    var log = base(ids.nextID())
                    log["programId"] = .string(programID)
                    log["exerciseId"] = .string(exerciseID)
                    log["setPlanId"] = .string(planID)
                    log["week"] = .numeric(pl.week)
                    log["date"] = .numeric(date)
                    log["actualWeight"] = pl.actual?.weight.map(RecordValue.numeric)
                    log["actualReps"] = pl.actual?.reps.map(RecordValue.numeric)
                    log["actualTime"] = pl.actual?.time.map(RecordValue.numeric)
                    log["done"] = .bool(pl.actual != nil)
                    logs.append(.object(log))
                    if pl.actual == nil { skipped += 1 } else { logged += 1 }
                }
            }
            tabs.append(SheetTab(tab: item.sheet.name, day: d.name, kind: item.p.kind,
                                 exercises: item.p.exercises.count, loggedSets: logged, skippedSets: skipped))
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let file: RecordValue = [
            "format": .string(ProgramImport.format),
            "version": .integer(Int64(ProgramImport.version)),
            "exportedAt": .string(formatter.string(from: Date(timeIntervalSince1970: at / 1000))),
            "program": .object(program),
            "days": .array(days),
            "exercises": .array(exercises),
            "setPlans": .array(plans),
            "setLogs": .array(logs),
        ]
        return SheetProgramFile(file: file, tabs: tabs)
    }
}
