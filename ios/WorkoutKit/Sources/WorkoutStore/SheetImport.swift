import Foundation
import WorkoutDomain

/// A reviewed spreadsheet import: the program file it became, already
/// validated like any program file, and how each tab was read.
public struct SheetImportPreview: Sendable {
    public let program: ProgramFilePreview
    public let tabs: [SheetTab]
    public var loggedSets: Int { tabs.reduce(0) { $0 + $1.loggedSets } }
    public var skippedSets: Int { tabs.reduce(0) { $0 + $1.skippedSets } }
}

/// Temporary IDs for the converted file. Importing remaps every one of them.
private final class SheetIDs: IDSource, @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0
    func nextID() -> String {
        lock.withLock {
            next += 1
            return "sheet-\(next)"
        }
    }
}

/// An .xlsx training sheet converted to a program file. Nothing is saved.
public struct SheetFile: Sendable {
    let program: ProgramFile
    let tabs: [SheetTab]

    public init(_ data: Data, fileName: String, at now: Int64) throws {
        try Task.checkCancellation()
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        let sheets = try SpreadsheetReader.read(data)
        let converted = try SheetProgram.convert(sheets, name: Self.programName(fileName), now: now, ids: SheetIDs())
        do {
            program = try ProgramFile(converted.file.jsonData())
        } catch let error where error is DomainError || (error as? StoreError) == .invalidRecord {
            // A cell the converter carried over that no program can hold: an overlong name, a week
            // past the limit. The web would import it anyway.
            throw SheetImportError.invalidContents
        }
        tabs = converted.tabs
    }

    /// The web's name, the file name without ".xlsx", within the program name limit.
    static func programName(_ fileName: String) -> String {
        var name = SheetProgram.programName(fileName: fileName)
        while name.utf16.count > Limits.name { name.removeLast() }
        return name
    }
}

extension StoreCommand {
    /// Confirm the returned program with confirmProgramImport, which imports
    /// it in one transaction and checks that a backup still fits.
    public func previewSheetImport(_ sheet: SheetFile) throws -> SheetImportPreview {
        SheetImportPreview(program: try previewProgramImport(sheet.program), tabs: sheet.tabs)
    }
}

extension WorkoutStore {
    public func previewSheetImport(_ data: Data, fileName: String, in space: ShownSpace,
                                   at now: Int64) throws -> SheetImportPreview {
        let sheet = try SheetFile(data, fileName: fileName, at: now)
        return try command(in: space) { try $0.previewSheetImport(sheet) }
    }
}
