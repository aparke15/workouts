import CoreTransferable
import Foundation
import SQLite3
import UniformTypeIdentifiers
import WorkoutDomain
import WorkoutStore
import WorkoutSync

struct BackupExport: Transferable {
    let data: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { $0.data }
    }
}

enum BackupFiles {
    static func formattedDate(_ value: RecordValue) -> String {
        guard let text = value.text, text.utf8.count <= 64 else { return "Unknown date" }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = parser.date(from: text) ?? ISO8601DateFormatter().date(from: text)
        return date?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown date"
    }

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

    // Reading a large file takes a while. These run off the main actor.
    static func backup(_ data: Data, now: Int64) async throws -> BackupFile { try BackupFile(data, now: now) }
    static func program(_ data: Data) async throws -> ProgramFile { try ProgramFile(data) }
    static func sheet(_ data: Data, name: String, at: Int64) async throws -> SheetFile {
        try SheetFile(data, fileName: name, at: at)
    }

    static func canRetryRestore(_ error: Error) -> Bool {
        switch error {
        case CocoaError.fileWriteOutOfSpace: true
        case StoreError.sqlite(let code, _, _): [SQLITE_FULL, SQLITE_BUSY, SQLITE_LOCKED, SQLITE_IOERR].contains(code)
        default: false
        }
    }

    // File provider and SQLite errors may contain paths or personal data.
    static func message(_ error: Error, restoring: Bool = false) -> String {
        if restoring {
            switch error {
            case PhoneBackupError.tooManyRows(.account):
                return "Nothing changed. The combined account would exceed 20,000 records. Skip account records or choose a smaller backup."
            case PhoneBackupError.tooManyRows(.space):
                return "Nothing changed. The combined space, including recalculated goals, would exceed 100,000 records. Choose a smaller backup."
            case PhoneBackupError.fileTooLarge:
                return "Nothing changed. The combined backup would exceed 64 MiB. Skip account records if included or choose a smaller backup."
            case PhoneBackupError.rowsWouldBeSkipped(let skipped):
                if (skipped["tooLarge"].int ?? 0) > 0 {
                    return "Nothing changed. A record would exceed the backup size limit after merging. Choose a backup with smaller records."
                }
                if (skipped["future"].int ?? 0) > 0 {
                    return "Nothing changed. Some updates are more than an hour ahead. Check the clock and reopen the backup."
                }
                return "Nothing changed. The combined data couldn’t be backed up. Keep the original and choose another backup."
            case StoreError.invalidRecord, is DecodingError, is DomainError:
                return "Nothing changed. Some records or recalculated goals are incompatible with this version. Keep the original and choose another backup."
            default: break
            }
        }
        return switch error {
        case PhoneBackupError.loading: "Wait for this space to finish loading, then try again."
        case PhoneBackupError.workoutInProgress: "Finish or discard your workout before using backups."
        case PhoneBackupError.fileTooLarge: "The file exceeds the 64 MiB limit."
        case PhoneBackupError.unsupportedSource: "Nothing in this backup can be restored here."
        case PhoneBackupError.unsupportedDestination, StoreError.wrongSpace:
            "The programs on this iPhone changed. Close this and try again."
        case let problem as ProgramPermissionError: TrainingModel.refusal(problem)
        case let problem as AccountError: AccountModel.message(problem)
        case PhoneBackupError.tooManyRows(let set):
            set == .space ? "This space exceeds 100,000 records." : "This account exceeds 20,000 records."
        case PhoneBackupError.rowsWouldBeSkipped(let skipped):
            "A complete backup couldn’t be made. " + (BackupRules.describeSkipped(skipped) ?? "Check the records.")
        case let problem as DomainError where problem.message == BackupRules.notABackup(["format": "liftlog"]):
            "This file contains one program. Open Program files to import it."
        case let problem as DomainError: problem.message
        case is DecodingError: "The JSON file is damaged or incomplete. Choose another copy."
        case CocoaError.fileWriteOutOfSpace, StoreError.sqlite(code: SQLITE_FULL, extendedCode: _, message: _):
            "Storage is full. Free up space and try again."
        case StoreError.invalidRecord: "Some records are incompatible with this version. Keep your original data."
        case StoreError.sqlite(let code, _, _) where [SQLITE_BUSY, SQLITE_LOCKED, SQLITE_IOERR].contains(code):
            "The database is temporarily unavailable. Try again in a moment."
        case is StoreError: "The database is unavailable. Reopen the app and check your records."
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
        if flags.contains("-resultsFile") {
            try results().write(to: file, options: .atomic)
            return file
        }
        if flags.contains("-localGoalFile") || flags.contains("-incomingGoalFile") {
            let data = try goals(incoming: flags.contains("-incomingGoalFile"),
                                 competing: flags.contains("-competingLog"), multiple: flags.contains("-multipleGoals"),
                                 changedCounting: flags.contains("-changedCounting"))
            try data.write(to: file, options: .atomic)
            return file
        }
        let oversized = flags.contains("-oversizedPlan")
        if flags.contains("-incompatibleBackup") || oversized {
            let exercise = String(repeating: "e", count: oversized ? 1 : 100)
            var rows: [RecordKind: [RecordValue]] = [
                .programs: [["id": "p", "name": "Strength", "weeks": 1, "isTemplate": false, "updatedAt": 1]],
                .days: [["id": "d", "programId": "p", "name": "Day", "order": 0, "type": "strength", "updatedAt": 1]],
                .exercises: [[
                    "id": .string(exercise), "programId": "p", "dayId": "d", "name": "Press", "order": 0,
                    "activeFromWeek": 1, "metric": "reps_only", "repRange": "8", "restSeconds": 0, "defaultSets": 1,
                    "weekSetCounts": [:], "progression": ["type": "none", "unit": "kg", "increment": 0], "updatedAt": 1,
                ]],
            ]
            if oversized {
                var plan: RecordValue.Fields = [
                    "id": "e:w1:s1", "exerciseId": "e", "programId": "p", "week": 1, "setNumber": 1,
                    "updatedAt": 2, "extra": "",
                ]
                let overhead = try RecordValue.object(plan).jsonData().count
                plan["extra"] = .string(String(repeating: "x", count: BackupRules.spaceBytes - overhead))
                rows[.setPlans] = [.object(plan)]
            }
            let data = try BackupRules.phoneSnapshot(rows, at: 100).jsonData()
            try data.write(to: file, options: .atomic)
            return file
        }
        let text = #"""
        {"format":"liftlog-backup","version":1,"exportedAt":"2026-01-01T12:00:00.000Z","source":"phone",
        "spaces":[{"name":"this phone","role":"trainer","id":null,"personal":true,"records":{
        "programs":[{"id":"test","name":"Restored strength","weeks":3,"isTemplate":false,"updatedAt":5}],
        "programStates":[{"id":"test","programId":"test","status":"active","updatedAt":5}],
        "days":[{"id":"bad","programId":"","updatedAt":1}],"unknown":[{}]}}],
        "account":{"accountSettings":[{"id":"a","unit":"kg","updatedAt":3600001}]}}
        """#
        try Data((flags.contains("-damagedBackup") ? "{" : text).utf8).write(to: file, options: .atomic)
        return file
    }

    // Two real anonymous files. A logged second set freezes the local
    // week. The backup adds a third result and changes the first goal.
    private static func results() throws -> Data {
        var rows: [RecordKind: [RecordValue]] = [
            .programs: [
                ["id": "p", "name": "Winter", "weeks": 2, "isTemplate": false, "endedAt": 10, "updatedAt": 10],
                ["id": "t", "name": "Summer", "weeks": 2, "isTemplate": true, "updatedAt": 1],
            ],
        ]
        for id in ["p", "t"] {
            rows[.days, default: []].append(["id": .string(id), "programId": .string(id), "name": "Lift",
                                             "type": "strength", "order": 0, "updatedAt": 1])
        }
        for (index, key) in ["row", "press", "target", "blank"].enumerated() {
            let program: RecordValue = index < 2 ? "p" : "t"
            var ex: RecordValue.Fields = [
                "id": .string(key), "programId": program, "dayId": program, "order": .integer(Int64(index)),
                "name": key == "row" ? "Bent-over dumbbell row" : "Press", "metric": "weight_reps", "activeFromWeek": 1,
                "weekSetCounts": [:], "repRange": "8-12", "defaultSets": 1, "restSeconds": 30,
                "progression": ["type": "double_progression", "unit": "kg", "increment": .numeric(2.5)], "updatedAt": 1,
            ]
            if key == "target" { ex["perSide"] = ["weight": true]; ex["startWeight"] = 12 }
            if key == "blank" { ex["perSide"] = ["amount": true] }
            rows[.exercises, default: []].append(.object(ex))
            guard program == "p" else { continue }
            for week in 1...2 {
                let id = RecordValue.string("\(key):w\(week):s1")
                let weight: RecordValue = key == "press" ? 40 : (week == 1 ? 15 : 20)
                rows[.setPlans, default: []].append(["id": id, "programId": "p", "exerciseId": .string(key),
                    "week": .integer(Int64(week)), "setNumber": 1, "goalWeight": weight, "goalReps": 12, "updatedAt": 1])
                rows[.setLogs, default: []].append(["id": id, "programId": "p", "exerciseId": .string(key),
                    "week": .integer(Int64(week)), "setPlanId": id, "date": 2, "done": true, "actualWeight": weight,
                    "actualReps": 12, "updatedAt": 2])
            }
        }
        return try BackupRules.phoneSnapshot(rows, at: 100).jsonData()
    }

    /// What another device synced for the program in `-localGoalFile`.
    static func accountGoals() throws -> Data {
        let flags = ProcessInfo.processInfo.arguments
        return try goals(incoming: true, competing: flags.contains("-competingLog"), multiple: false,
                         changedCounting: flags.contains("-changedCounting"))
    }

    private static func goals(incoming: Bool, competing: Bool, multiple: Bool, changedCounting: Bool) throws -> Data {
        var rows: [RecordKind: [RecordValue]] = [
            .programs: [["id": "p", "name": "Strength", "weeks": 1, "isTemplate": false, "createdAt": 1, "updatedAt": 1]],
            .programStates: [["id": "p", "programId": "p", "status": "active", "updatedAt": 1]],
            .days: [["id": "d", "programId": "p", "name": "Monday", "type": "strength", "order": 0,
                     "createdAt": 1, "updatedAt": 1]],
        ]
        if multiple {
            rows[.days, default: []].append(["id": "d2", "programId": "p", "name": "Thursday",
                                             "type": "strength", "order": 1, "createdAt": 1, "updatedAt": 1])
        }
        // Monday starts with a replacement. The giver has no visible
        // plan that week. Thursday starts its own numbering at one.
        for key in multiple ? ["giver", "Press", "PressB", "PressC"] : ["Press"] {
            let id = RecordValue.string(key)
            var exercise: RecordValue.Fields = [
                "id": id, "programId": "p", "dayId": key == "PressC" ? "d2" : "d", "name": "Press",
                "order": key == "PressB" ? 1 : 0,
                "metric": "weight_reps", "activeFromWeek": 1, "weekSetCounts": [:],
                "repRange": "8", "defaultSets": 3, "startWeight": 40, "restSeconds": 60,
                "progression": ["type": "none", "unit": key == "Press" ? "kg" : "lb", "increment": 0],
                "createdAt": 1, "updatedAt": 1,
            ]
            if key == "PressB" {
                exercise["perSide"] = ["weight": true, "amount": true]
            } else if changedCounting {
                exercise["perSide"] = ["weight": true]
                exercise["updatedAt"] = 20
            }
            if key == "giver" {
                exercise["name"] = "Fly"
                exercise["weekSetCounts"] = ["1": 0]
            } else if multiple && key == "Press" {
                exercise["order"] = .fraction(0.5)
                exercise["swapOf"] = "giver"
                exercise["activeUntilWeek"] = 1
            }
            rows[.exercises, default: []].append(.object(exercise))
            if key == "giver" { continue }
            for n in 1...3 {
                var plan: RecordValue.Fields = [
                    "id": .string("\(key):w1:s\(n)"), "programId": "p", "exerciseId": id,
                    "week": 1, "setNumber": .integer(Int64(n)), "goalWeight": 40, "goalReps": 8,
                    "createdAt": 1, "updatedAt": 1,
                ]
                if n == 1 {
                    plan["updatedAt"] = incoming ? 20 : 10
                    if incoming && key == "PressB" {
                        plan["goalWeight"] = 0
                        plan["goalTime"] = 30
                    } else {
                        plan["override"] = ["weight": incoming ? 80 : 60, "propagate": .bool(!incoming)]
                    }
                }
                rows[.setPlans, default: []].append(.object(plan))
            }
            let set = incoming && !competing ? 3 : 2
            rows[.setLogs, default: []].append([
                "id": .string("\(key)-\(set)"), "programId": "p", "exerciseId": id, "week": 1,
                "setPlanId": .string("\(key):w1:s\(set)"), "date": 1, "done": true,
                "actualWeight": incoming ? 55 : 50, "actualReps": 7, "createdAt": 1, "updatedAt": incoming ? 20 : 10,
            ])
        }
        if incoming { rows[.accountSettings] = [["id": "settings", "unit": "kg", "updatedAt": 20]] }
        return try BackupRules.phoneSnapshot(rows, at: incoming ? 20 : 10).jsonData()
    }
}
#endif
