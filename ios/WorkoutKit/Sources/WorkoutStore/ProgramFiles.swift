import Foundation
import WorkoutDomain

public enum ProgramFileError: Error, Equatable {
    case fullBackup, wrongFormat, unsupportedVersion, deletedProgram, unknownRecords, collision
}

/// Bind each export selection and import preview to one store and one visit
/// to a space. Signed out, also to the version it was read at.
fileprivate struct ProgramFileContext: Sendable {
    let connection: UUID
    let space: ShownSpace
    let revision: Int64
}

/// A program file that passed every check that doesn't need the store.
/// Reading one can be slow. Do it off the main actor and outside a transaction.
public struct ProgramFile: Sendable {
    let value: RecordValue
    let count: Int

    public init(_ data: Data) throws {
        try Task.checkCancellation()
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        let raw = try RecordValue(json: data)
        if raw["format"] == .string(BackupRules.format) { throw ProgramFileError.fullBackup }
        guard raw["format"] == .string(ProgramImport.format) else { throw ProgramFileError.wrongFormat }
        guard raw["version"].int == ProgramImport.version else { throw ProgramFileError.unsupportedVersion }
        let known: Set<RecordKey> = ["format", "version", "exportedAt", "program"]
        let arrays = ProgramImport.exported.filter { $0 != .programs }.map { RecordKey($0.rawValue) }
        guard let keys = raw.fields?.keys, known.union(arrays).isSuperset(of: keys)
        else { throw ProgramFileError.unknownRecords }
        count = ProgramImport.exported.reduce(0) { $0 + raw.rows($1).count }
        guard count <= BackupRules.spaceRows else { throw PhoneBackupError.tooManyRows(.space) }
        value = try ProgramImport.parse(raw)
        guard value["program"]["deletedAt"] == .null else { throw ProgramFileError.deletedProgram }
        try value.checkSlotReferences()
    }
}

public enum ProgramFileStatus: Sendable, Equatable {
    case program(ProgramStatus), template, draft
}

public enum ProgramImportDisposition: Sendable, Equatable {
    case inactive, ended, template
}

public struct ProgramFileEntry: Identifiable, Sendable {
    public let id: RecordKey
    public let name: String
    public let status: ProgramFileStatus
    public var active: Bool { status == .program(.active) }
    public let createdAt: Double?
    fileprivate let context: ProgramFileContext
}

public struct ProgramFilePreview: Sendable {
    public var destination: ShownSpace { context.space }
    public var name: String { file["program"].displayName }
    // The remapper strips draft and copies both legacy fields. Templates
    // stay outside the lineup even if they also carry an end date.
    public var disposition: ProgramImportDisposition {
        if file["program"]["isTemplate"] == true { return .template }
        return file["program"].has("endedAt") ? .ended : .inactive
    }
    public var exportedAt: RecordValue { file["exportedAt"] }
    public let count: Int
    public func count(_ kind: RecordKind) -> Int { file.rows(kind).count }
    /// Workout notes of the file that a client's space can't take from a trainer.
    public let notesLeftOut: Int
    fileprivate let file: RecordValue
    fileprivate let context: ProgramFileContext
}

public struct ProgramImportResult: Sendable {
    public let id: RecordKey
    public let entries: [ProgramFileEntry]
    public let snapshot: TrainingSnapshot
}

private extension RecordValue {
    var displayName: String {
        guard let name = self["name"].text, !name.isEmpty else { return "Untitled program" }
        return name
    }

    func rows(_ kind: RecordKind) -> [RecordValue] {
        kind == .programs ? [self["program"]] : self[kind.rawValue].elements ?? []
    }

    // The v1 remapper shares one ID map. A slot ID also used as an
    // exercise ID, for example, would rewrite its own parent during remap.
    func checkSlotReferences() throws {
        var slots = [RecordKey: RecordKind]()
        for kind in ProgramImport.exported where kind.hasSlot {
            for row in rows(kind) {
                try Task.checkCancellation()
                guard slots.updateValue(kind, forKey: row.id) == nil else { throw StoreError.invalidRecord }
            }
        }
        for kind in ProgramImport.exported {
            for row in rows(kind) {
                try Task.checkCancellation()
                if let slot = slots[row.id], slot != kind { throw StoreError.invalidRecord }
                for (field, target) in kind.references {
                    if let key = row[field].key, let slot = slots[key], slot != target { throw StoreError.invalidRecord }
                }
            }
        }
    }
}

extension StoreCommand {
    private var fileContext: ProgramFileContext {
        .init(connection: db.connectionID, space: space, revision: snapshotRevision)
    }

    /// A sync can change other rows at any moment while signed in. An import
    /// only adds new records and an export reads the program again, so only
    /// the space has to be the same. Signed out, nothing else writes.
    private func check(_ context: ProgramFileContext) throws {
        guard context.connection == db.connectionID else { throw PhoneBackupError.stalePreview }
        guard context.space == space else { throw StoreError.wrongSpace }
        guard space.owner != .anonymous || context.revision == version - 1 else { throw PhoneBackupError.stalePreview }
    }

    public func programFiles() throws -> [ProgramFileEntry] {
        try checkBackupReady()
        return try programEntries(fileContext)
    }

    /// Anyone who can see a program may export it, a trainer's client too (web Programs).
    public func exportProgram(_ entry: ProgramFileEntry, at: Int64) throws -> Data {
        try checkBackupReady()
        try check(entry.context)
        if space.owner != .anonymous {
            let program = try record(.programs, key: entry.id)
            guard program != nil, program?.deletedAt == nil else { throw PhoneBackupError.stalePreview }
        }
        return try encodeProgram(entry.id, at: at)
    }

    /// Imports go into the shown space. A client's programs are their
    /// trainer's to add (web useCanEdit). The review says what stays out.
    public func previewProgramImport(_ file: ProgramFile) throws -> ProgramFilePreview {
        try checkBackupReady()
        try checkMayEdit()
        guard try checkBackupRowCounts() >= file.count else { throw PhoneBackupError.tooManyRows(.space) }
        let (value, left) = programFile(file.value)
        return ProgramFilePreview(count: file.count - left.rows, notesLeftOut: left.notes, file: value, context: fileContext)
    }

    public func confirmProgramImport(_ preview: ProgramFilePreview, _ stamp: TrainingWrite) throws -> ProgramImportResult {
        try checkBackupReady()
        try checkMayEdit()
        try check(preview.context)
        let id = try importProgram(preview.file, stamp)
        // A successful import must still fit in a complete phone backup.
        _ = try checkedPhoneBackup(at: stamp.at)
        return try ProgramImportResult(id: id, entries: programEntries(fileContext), snapshot: trainingSnapshot())
    }
}

/// Signed-out calls straight to the writer.
extension WorkoutStore {
    public func programFiles(in space: ShownSpace) throws -> [ProgramFileEntry] {
        try command(in: space) { try $0.programFiles() }
    }

    public func exportProgram(_ entry: ProgramFileEntry, at: Int64) throws -> Data {
        guard entry.context.connection == database.connectionID else { throw PhoneBackupError.stalePreview }
        return try command(in: entry.context.space) { try $0.exportProgram(entry, at: at) }
    }

    public func previewProgramImport(_ data: Data, in space: ShownSpace) throws -> ProgramFilePreview {
        let file = try ProgramFile(data)
        return try command(in: space) { try $0.previewProgramImport(file) }
    }

    public func confirmProgramImport(_ preview: ProgramFilePreview, _ stamp: TrainingWrite) throws -> ProgramImportResult {
        guard preview.context.connection == database.connectionID else { throw PhoneBackupError.stalePreview }
        return try command(in: preview.destination) { try $0.confirmProgramImport(preview, stamp) }
    }
}

private extension StoreCommand {
    func programEntries(_ context: ProgramFileContext) throws -> [ProgramFileEntry] {
        let states = try Dictionary(uniqueKeysWithValues: programSchedule().entries.map { ($0.id, $0.status) })
        return try db.rows("""
            SELECT payload FROM records WHERE owner = ? AND space = ? AND record_set = 'space'
                AND kind = 'programs' AND deleted_at IS NULL AND id <> ?
            """, space.bindings + [SlotID.oneOffs.binding]) { row in
                try Task.checkCancellation()
                let program = try RecordValue(json: row.blob(0))
                guard RecordKind.programs.isValid(program) else { throw StoreError.invalidRecord }
                let status: ProgramFileStatus
                if program["isTemplate"] == true { status = .template }
                else if program["draft"] == true { status = .draft }
                else if let state = states[program.id] { status = .program(state) }
                else { throw StoreError.invalidRecord }
                return ProgramFileEntry(id: program.id, name: program.displayName, status: status,
                                        createdAt: program["createdAt"].number, context: context)
            }.sorted {
                let l = $0.createdAt ?? 0, r = $1.createdAt ?? 0
                return l == r ? $0.id < $1.id : l > r
            }
    }

    func encodeProgram(_ id: RecordKey, at: Int64) throws -> Data {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var fields: RecordValue.Fields = [
            "format": .string(ProgramImport.format), "version": .integer(Int64(ProgramImport.version)),
            "exportedAt": .string(formatter.string(from: Date(timeIntervalSince1970: Double(at) / 1000))),
        ]
        var remaining = BackupRules.maxFileBytes
        var available = BackupRules.spaceRows
        for kind in ProgramImport.exported {
            let rows = try db.rows("""
                SELECT payload, length(CAST(payload AS BLOB)) FROM records
                WHERE owner = ? AND space = ? AND record_set = 'space' AND program_id = ? AND kind = ?
                """, space.bindings + [id.binding, .text(kind.rawValue)]) { row -> RecordValue in
                    try Task.checkCancellation()
                    guard available > 0 else { throw PhoneBackupError.tooManyRows(.space) }
                    available -= 1
                    guard row.integer(1) <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
                    let value = try RecordValue(json: row.blob(0)).sanitizedFileRow()
                    guard kind.program(of: value) == id else { throw StoreError.invalidRecord }
                    remaining -= try value.jsonData().count
                    guard remaining >= 0 else { throw PhoneBackupError.fileTooLarge }
                    return value
                }.sorted { $0.id < $1.id }
            if kind == .programs {
                guard let program = rows.first, program["deletedAt"] == .null else { throw StoreError.invalidRecord }
                fields["program"] = program
            } else {
                fields[kind.rawValue] = .array(rows)
            }
        }
        let file = try ProgramImport.parse(.object(fields))
        try file.checkSlotReferences()
        let data = try file.jsonData()
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        return data
    }

}

extension StoreCommand {
    /// The file as this space can take it. The server refuses a workout note
    /// from a trainer in a client's space (checkMayWriteNotes). The replies
    /// stay out too: alone, one reads as the answer to a deleted note.
    func programFile(_ file: RecordValue) -> (file: RecordValue, left: (notes: Int, rows: Int)) {
        guard trainsClient, var fields = file.fields else { return (file, (0, 0)) }
        let notes = file.rows(.exerciseNotes).count, replies = file.rows(.noteReplies).count
        for kind in [RecordKind.exerciseNotes, .noteReplies] { fields[RecordKey(kind.rawValue)] = .array([]) }
        return (.object(fields), (notes, notes + replies))
    }

    func importProgram(_ source: RecordValue, _ stamp: TrainingWrite) throws -> RecordKey {
        let (file, _) = programFile(source)
        let mapped = ProgramImport.remap(file, now: stamp.at, ids: stamp.ids, freshUnscopedMarkers: true)
        _ = try insertRemappedProgram(file, mapped: mapped)
        return mapped["program"].id
    }
}

extension StoreCommand {
    /// Both file imports and first-load copies allocate a completely separate
    /// graph. A staged row is just as much a collision as a visible record.
    func insertRemappedProgram(_ file: RecordValue, mapped: RecordValue,
                               staged: RecordValue? = nil) throws -> [RecordKey: RecordKey] {
        try file.checkSlotReferences()
        let id = mapped["program"].id
        // Orphan states or children could otherwise silently attach to the new program.
        guard id != SlotID.oneOffs, try db.integer("""
            SELECT count(*) FROM records WHERE owner = ? AND space = ? AND program_id = ?
            """, space.bindings + [id.binding]) == 0, try record(.programStates, key: id) == nil
        else { throw ProgramFileError.collision }

        // Require a one-to-one mapping, including dangling references. A missing
        // target may stay missing, but it must never resolve to an unrelated row.
        var keys = [RecordKey: RecordKey]()
        for kind in ProgramImport.exported {
            for (source, target) in zip(file.rows(kind), mapped.rows(kind)) {
                try Task.checkCancellation()
                for (field, destination) in [("id", kind)] + kind.references {
                    guard let old = source[field].key, let new = target[field].key else { continue }
                    if let prior = keys[old], prior != new { throw ProgramFileError.collision }
                    keys[old] = new
                    guard try record(destination, key: new) == nil else { throw ProgramFileError.collision }
                }
            }
        }
        let fresh = Set(keys.values)
        guard fresh.count == keys.count, fresh.isDisjoint(with: keys.keys) else { throw ProgramFileError.collision }
        if let staged {
            for kind in RecordKind.allCases where kind.set == .space {
                for row in staged[kind.rawValue].elements ?? [] {
                    try Task.checkCancellation()
                    for field in ["id", "programId"] + kind.references.map(\.0) {
                        if let key = row[field].key, fresh.contains(key) { throw ProgramFileError.collision }
                    }
                }
            }
        }

        // A vacant ID can still be referenced by an older workout, log or
        // queued program. Import must not silently repair those missing links.
        let incoming = Dictionary(uniqueKeysWithValues: ProgramImport.exported.map {
            ($0, Set(mapped.rows($0).map(\.id)))
        })
        let _: [Void] = try db.rows("""
            SELECT kind, payload FROM records WHERE owner = ? AND space = ? AND record_set = 'space'
            """, space.bindings) { row in
                try Task.checkCancellation()
                guard let kind = row.text(0).flatMap(RecordKind.init(rawValue:)) else { throw StoreError.invalidRecord }
                let references = kind.references
                guard !references.isEmpty else { return }
                let value = try RecordValue(json: row.blob(1))
                for (field, destination) in references {
                    if let key = value[field].key, incoming[destination]?.contains(key) == true {
                        throw ProgramFileError.collision
                    }
                }
            }

        // Insert exactly the mapped history. Regeneration would change archived
        // plans and manual goals. No program state or account rows are written.
        for kind in ProgramImport.exported {
            for row in mapped.rows(kind) {
                try Task.checkCancellation()
                try insert(kind, staged == nil ? row.sanitizedFileRow() : row)
            }
        }
        return keys
    }
}
