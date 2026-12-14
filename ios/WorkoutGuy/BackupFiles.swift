import CoreTransferable
import Foundation
import SQLite3
import UniformTypeIdentifiers
import WorkoutDomain
import WorkoutStore

struct BackupExport: Transferable {
    let data: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { $0.data }
    }
}

enum BackupFiles {
    // Run file provider coordination and blocking reads off the main actor.
    // Some URLs inside our container are readable without a security scope.
    static func read(_ url: URL) async throws -> Data {
        try Task.checkCancellation()
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var result: Result<Data, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &error) { file in
            result = Result {
                try Task.checkCancellation()
                let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true else { throw CocoaError(.fileReadUnknown) }
                if let size = info.fileSize, size > BackupRules.maxFileBytes { throw PhoneBackupError.fileTooLarge }
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                return try BackupReader.read(handle)
            }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    // File provider and SQLite errors may contain paths or personal data.
    static func message(_ error: Error) -> String {
        switch error {
        case PhoneBackupError.loading: "Wait for this space to finish loading, then try again."
        case PhoneBackupError.workoutInProgress: "Finish or discard your workout before using backups."
        case PhoneBackupError.fileTooLarge: "The file exceeds the 64 MiB limit."
        case PhoneBackupError.unsupportedSource: "Choose a personal phone backup made without sync."
        case PhoneBackupError.unsupportedDestination, StoreError.wrongSpace:
            "Backups are available only for the personal space on this iPhone while signed out."
        case PhoneBackupError.tooManyRows(let set):
            set == .space ? "This space exceeds 100,000 records." : "This account exceeds 20,000 records."
        case PhoneBackupError.rowsWouldBeSkipped(let skipped):
            "A complete backup couldn’t be made. " + (BackupRules.describeSkipped(skipped) ?? "Check the records.")
        case let problem as DomainError where problem.message == BackupRules.notABackup(["format": "liftlog"]):
            "This file contains one program. Choose a full phone backup."
        case let problem as DomainError: problem.message
        case is DecodingError: "The JSON file is damaged or incomplete. Choose another copy."
        case CocoaError.fileWriteOutOfSpace, StoreError.sqlite(code: SQLITE_FULL, extendedCode: _, message: _):
            "Storage is full. Free up space and try again."
        case is StoreError: "Check your available storage and try again."
        default: "Check that the file or folder is available on this iPhone and try again."
        }
    }
}

#if DEBUG
// Only UUID-scoped UI tests substitute a local URL for a Files selection.
enum BackupTestFiles {
    static var directory: URL? {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("-testBackupFiles"),
              let id = UUID(uuidString: process.environment["WORKOUT_TEST_ID"] ?? "") else { return nil }
        return URL.applicationSupportDirectory.appending(path: "UITests/\(id.uuidString)")
    }

    static func source(in directory: URL) throws -> URL {
        let flags = ProcessInfo.processInfo.arguments
        if flags.contains("-readTestExport") { return directory.appending(path: "export.json") }
        let file = directory.appending(path: "source.json")
        let text = #"""
        {"format":"liftlog-backup","version":1,"exportedAt":"2026-01-01T12:00:00.000Z","source":"phone",
        "spaces":[{"name":"this phone","role":"trainer","id":null,"personal":true,"records":{
        "programs":[{"id":"test","name":"Restored strength","weeks":3,"isTemplate":false,"updatedAt":5}],
        "programStates":[{"id":"test","programId":"test","status":"active","updatedAt":5}],
        "days":[{"id":"bad","programId":"","updatedAt":1}],"unknown":[{}]}}],
        "account":{"accountSettings":[{"id":"a","unit":"kg","updatedAt":2}]}}
        """#
        try Data((flags.contains("-damagedBackup") ? "{" : text).utf8).write(to: file, options: .atomic)
        return file
    }
}
#endif
