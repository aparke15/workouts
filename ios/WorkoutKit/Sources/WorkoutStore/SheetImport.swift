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

extension WorkoutStore {
    /// Reads an .xlsx training sheet into a program preview. Nothing is
    /// saved: confirm the returned program with confirmProgramImport, which
    /// imports it in one transaction and checks that a backup still fits.
    public func previewSheetImport(_ data: Data, fileName: String, in space: ShownSpace,
                                   at now: Int64) throws -> SheetImportPreview {
        try Task.checkCancellation()
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        // Reject an ineligible destination before decoding any workbook data.
        // The program preview and confirmation still recheck the current space.
        guard space.owner == .anonymous, space.id == ShownSpace.local.id else {
            throw PhoneBackupError.unsupportedDestination
        }
        let sheets = try SpreadsheetReader.read(data)
        let converted = try SheetProgram.convert(sheets, name: Self.sheetProgramName(fileName), now: now,
                                                 ids: SheetIDs())
        let program: ProgramFilePreview
        do {
            program = try previewProgramImport(converted.file.jsonData(), in: space)
        } catch let error where error is DomainError || (error as? StoreError) == .invalidRecord {
            // A cell the converter carried over that no program can hold: an overlong name, a week
            // past the limit. The web would import it anyway.
            throw SheetImportError.invalidContents
        }
        return SheetImportPreview(program: program, tabs: converted.tabs)
    }

    /// The web's name, the file name without ".xlsx", within the program name limit.
    static func sheetProgramName(_ fileName: String) -> String {
        var name = SheetProgram.programName(fileName: fileName)
        while name.utf16.count > Limits.name { name.removeLast() }
        return name
    }
}
