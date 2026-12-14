import XCTest

@testable import WorkoutDomain

/// The explicit allowlist keeps a new operation from silently becoming a skip.
enum Registry {
    static let deferred: Set<String> = [
        "account.deleteBodyEntry",
        "account.deleteTimer",
        "account.logBody",
        "account.saveTimer",
        "account.updateAccountSettings",
        "backup.applyRestore",
        "backup.firstDataAt",
        "backup.lastExportAt",
        "backup.phoneSnapshot",
        "backup.serverSnapshot",
        "backup.setLastExportAt",
        "checkIns.setCheckIn",
        "db.setSetting",
        "db.verno",
        "fixture.failAfter",
        "fixture.markAllPushed",
        "fixture.refuse",
        "fixture.updateRow",
        "io.exportProgram",
        "notes.earlierNote",
        "notes.setExerciseNote",
        "notes.setNoteReply",
        "oneOff.pastOneOffs",
        "oneOff.startOneOff",
        "repo.addCycles",
        "repo.addDay",
        "repo.addExercise",
        "repo.addWeek",
        "repo.archiveExercise",
        "repo.changeSetCount",
        "repo.clearGoalOverride",
        "repo.clearLog",
        "repo.copyProgram",
        "repo.createProgram",
        "repo.deleteDay",
        "repo.deleteProgram",
        "repo.endProgram",
        "repo.finishDraft",
        "repo.getActivePrograms",
        "repo.lastWeightFor",
        "repo.listDrafts",
        "repo.listPrograms",
        "repo.listRecentlyDeleted",
        "repo.logSet",
        "repo.programHasTraining",
        "repo.queueNext",
        "repo.removeLastWeek",
        "repo.removeSet",
        "repo.reopenProgram",
        "repo.restoreExercise",
        "repo.restoreProgram",
        "repo.setActiveProgram",
        "repo.setGoalOverride",
        "repo.setInactive",
        "repo.setProgramType",
        "repo.setSupersetWithNext",
        "repo.updateExercise",
        "repo.updateProgram",
        "stats.logSetWithOutcome",
        "swap.quickSwap",
        "swap.swap",
        "swap.unswap",
        "templates.createFromTemplate",
        "undo.undo",
        "undo.undoable",
        "views.dayView",
        "views.histories",
        "views.logsOf",
        "views.programView",
        "views.validateStoredRows",
        "views.weeklySummary",
        "workout.currentSession",
        "workout.deleteWorkout",
        "workout.discardWorkout",
        "workout.finishWorkout",
        "workout.pauseWorkout",
        "workout.resumeWorkout",
        "workout.startWorkout",
        "workout.storedSession",
    ]

    static var descriptor: JSON {
        let all = RecordKind.allCases
        func names(_ predicate: (RecordKind) -> Bool) -> JSON { .strings(all.filter(predicate).map(\.rawValue)) }
        var kinds = JSON.Fields()
        for kind in all {
            var d: JSON.Fields = [
                "set": kind.role == nil ? "account" : "space", "noun": .string(kind.noun),
                "clientWritable": .bool(kind.clientWritable), "trainerWritable": .bool(kind.trainerWritable),
                "slotId": .bool(kind.hasSlot),
            ]
            if let role = kind.role {
                d["role"] = .string(role.rawValue)
                d["refs"] = .object(
                    Dictionary(uniqueKeysWithValues: kind.references.map { (RecordKey($0.0), .string($0.1.rawValue)) }))
            }
            kinds[kind.rawValue] = .object(d)
        }
        return [
            "ALL_KINDS": names { _ in true }, "ACCOUNT_KINDS": names { $0.role == nil },
            "RECORD_KINDS": names { $0.role != nil },
            "CLIENT_WRITABLE": names(\.clientWritable), "TRAINER_UNWRITABLE": names { !$0.trainerWritable },
            "STRUCTURE_KINDS": names { $0.role == .structure },
            "TRAINED_KINDS": names { $0.role == .log && $0.clientWritable },
            "kinds": .object(kinds),
        ]
    }

    static let limits: JSON = [
        "id": .count(Limits.id), "name": .count(Limits.name), "notes": .count(Limits.notes),
        "exerciseNote": .count(Limits.exerciseNote), "weeks": .count(Limits.weeks), "sets": .count(Limits.sets),
        "value": .count(Limits.value), "tag": .count(Limits.tag), "tags": .count(Limits.tags),
        "checkIn": .count(Limits.checkIn),
    ]
    static let formats: JSON = [
        "BACKUP_FORMAT": .string(BackupRules.format), "BACKUP_VERSION": .count(BackupRules.version),
        "MAX_FILE_BYTES": .count(BackupRules.maxFileBytes), "MAX_SPACE_ROWS": .count(BackupRules.spaceRows),
        "MAX_ACCOUNT_ROWS": .count(BackupRules.accountRows), "MAX_SPACE_ROW_BYTES": .count(BackupRules.spaceBytes),
        "MAX_ACCOUNT_ROW_BYTES": .count(BackupRules.accountBytes), "MAX_AHEAD_MS": .count(BackupRules.maxAhead),
    ]
}

struct Replay {
    let dates: LocalDates
    let backup: BackupRules
    var training: TrainingInputs
    var rows: JSON
    var timer: WorkoutStopwatch?
    var day = [JSON]()
    var plans = [JSON]()
    var logs = JSON.Fields()
    var imports = [JSON]()

    /// Supply pure projections from preceding inputs and committed snapshots.
    /// None of these observations asserts that a write or transaction succeeded.
    mutating func observe(_ op: String, _ a: JSON, _ step: JSON, at: Int64) throws {
        guard !step.has("error") else { return }
        try training.observe(op, a, step["result"], at: at)
        switch op {
        case "workout.startWorkout": timer = WorkoutStopwatch(startedAt: at)
        case "workout.pauseWorkout": timer?.pause(at: at)
        case "workout.resumeWorkout": timer?.resume(at: at)
        case "workout.discardWorkout": timer = nil
        case "workout.finishWorkout":
            if step["result"] != .null, let timer {
                XCTAssertEqual(timer.finish(at: at), try step["result"].times)
                self.timer = nil
            }
        case "repo.updateProgram":
            var snapshot = try XCTUnwrap(rows.fields)
            var space = try XCTUnwrap(rows["space"].fields)
            space["programs"] = .array(
                (space["programs"]?.elements ?? []).map { row in
                    guard row["id"] == a["id"], var fields = row.fields else { return row }
                    fields["updatedAt"] = .integer(at)
                    return .object(fields)
                })
            snapshot["space"] = .object(space)
            rows = .object(snapshot)
        case "views.dayView":
            let items = try XCTUnwrap(step["result"]["exercises"].elements)
            day = []
            plans = []
            logs = [:]
            for item in items {
                var ex = training.exercises.first { $0.id == item.id }?.fields ?? item.fields ?? [:]
                if let label = item["superset"].text { ex["supersetId"] = .string(String(label.prefix(1))) }
                day.append(.object(ex))
                for set in try XCTUnwrap(item["sets"].elements) {
                    let id = try XCTUnwrap(set["planId"].key)
                    plans.append([
                        "id": .stringUnits(id), "exerciseId": item["id"], "week": a["week"], "setNumber": set["setNumber"],
                    ])
                    logs[id] = set.fields?["log"]
                }
            }
        case "repo.logSet", "stats.logSetWithOutcome":
            var log = a["actual"].fields ?? [:]
            log["done"] = a.fields?["done"] ?? true
            logs[try XCTUnwrap(a["planId"].key)] = .object(log)
        default: break
        }
    }

    mutating func run(_ op: String, _ a: JSON, at: Int64, ids: Counter) throws -> JSON {
        func kind() throws -> RecordKind { try XCTUnwrap(RecordKind(rawValue: a.requiredString("kind"))) }
        func string(_ s: String?) -> JSON { s.map(JSON.string) ?? .null }
        switch op {
        case "account.dateKey": return try .string(dates.dateKey(a.ms("t")))
        case "calendar.dayKey": return try .string(dates.dayKey(a.ms("t")))
        case "stats.weekStart": return try .integer(dates.weekStart(a.ms("t")))
        case "workout.activeMs": return timer.map { .integer($0.activeMs(at: at)) } ?? .null
        case "workoutTimes.fromLocalInput":
            return try dates.fromLocalInput(a.requiredString("value")).map(JSON.integer) ?? "NaN"
        case "workoutTimes.toLocalInput": return try .string(dates.localInput(a.ms("t")))
        case "workoutTimes.timesProblem": return try string(a["t"].times.problem(at: XCTUnwrap(a["at"].number)))
        case "workoutTimes.retime":
            return try .object(a["w"].times.applying(a["change"]).fields)
        case "workout.updateWorkoutTimes": return try training.edit(a, at: at)
        case "views.calendar": return training.calendar(dates)
        case "repo.recommendationsFor": return training.recommendations(a)
        case "ids.checkInIdFor": return try .string(SlotID.checkIn(a.requiredString("weekStart")))
        case "ids.exerciseNoteIdFor":
            return try .stringUnits(SlotID.exerciseNote(XCTUnwrap(a["exerciseId"].key), week: a.requiredInt("week")))
        case "ids.noteReplyIdFor":
            return try .stringUnits(SlotID.noteReply(XCTUnwrap(a["exerciseId"].key), week: a.requiredInt("week")))
        case "ids.planIdFor":
            return try .stringUnits(
                SlotID.plan(
                    XCTUnwrap(a["exerciseId"].key), week: a.requiredInt("week"), set: a.requiredInt("setNumber")))
        case "oneOff.ONE_OFFS_ID": return .stringUnits(SlotID.oneOffs)
        case "kinds.descriptor": return Registry.descriptor
        case "kinds.programOf": return try kind().program(of: a["row"]).map(JSON.stringUnits) ?? .null
        case "kinds.slotIdOf": return try kind().slotID(of: a["row"]).map(JSON.stringUnits) ?? .null
        case "validate.LIMITS": return Registry.limits
        case "validate.isValidAccountRecord", "validate.isValidRecord":
            let k = try kind()
            XCTAssertEqual(k.role == nil, op == "validate.isValidAccountRecord")
            return .bool(k.isValid(a["row"]))
        case "perSide.guessPerSide":
            return try Equipment.guessPerSide(name: a.requiredString("name"), metric: a.requiredString("metric"))
        case "setTypes.allowedTypes": return try .strings(SetRules.allowedTypes(a.requiredString("metric")))
        case "setTypes.allowedLastSet": return try .strings(SetRules.allowedLastSet(a.requiredString("metric")))
        case "setTypes.lastSetFor":
            return try string(SetRules.lastSetFor(a.requiredString("metric"), a["lastSet"].text))
        case "setTypes.dropWeight":
            let p = a["ex"]["progression"]
            return try .numeric(
                SetRules.dropWeight(
                    from: XCTUnwrap(a["from"].number), increment: XCTUnwrap(p["increment"].number),
                    unit: p.requiredString("unit")))
        case "views.exercisePlates":
            let ex = try XCTUnwrap(training.exercises.first { $0["id"] == a["exerciseId"] })
            return ["perSide": Equipment.perSide(of: ex), "usesBar": .bool(Equipment.usesBar(ex))]
        case "views.typesOf":
            let ex = try XCTUnwrap(training.exercises.first { $0["id"] == a["exerciseId"] })
            let mine = plans.filter { $0["exerciseId"] == ex["id"] && $0["week"] == a["week"] }
            return .array(mine.map { string(SetRules.typeOf(ex, plan: $0, plans: mine, log: logs[$0.id])) })
        case "views.afterSet":
            let plan = try XCTUnwrap(plans.first { $0["id"] == a["planId"] })
            return Supersets.afterSet(
                day: day, plans: plans, logged: Set(logs.keys), plan: plan, done: a["done"] != false)
        case "programImport.exportKinds":
            return [
                "EXPORT_FORMAT": .string(ProgramImport.format), "EXPORT_VERSION": .count(ProgramImport.version),
                "EXPORTED_KINDS": .strings(ProgramImport.exported.map(\.rawValue)),
                "NOT_EXPORTED": ProgramImport.exclusions,
            ]
        case "io.parseExport": return try ProgramImport.parse(a["raw"])
        case "io.importProgram":
            let result = ProgramImport.remap(a["data"], now: at, ids: ids)
            imports.append(result)
            return result["program"]["id"]
        case "backup.formats": return Registry.formats
        case "backup.backupFileName": return try .string(dates.backupFileName(at: a.ms("at")))
        case "backup.backupNudge": return .bool(BackupRules.shouldNudge(a["facts"]))
        case "backup.clientMayPush": return try .bool(BackupRules.clientMayPush(kind(), row: a["row"]))
        case "backup.clientTraining": return backup.clientTraining(a["rows"])
        case "backup.describeCounts": return .string(BackupRules.describeCounts(a["counts"]))
        case "backup.describeSkipped": return string(BackupRules.describeSkipped(a["skipped"]))
        case "backup.notABackup": return .string(BackupRules.notABackup(a["raw"]))
        case "backup.overlay":
            return backup.overlay(
                server: a["server"], phone: a["phone"],
                pending: Set(try XCTUnwrap(a["pending"].elements).map { try XCTUnwrap($0.key) }))
        case "backup.parseBackup": return try backup.parse(a["raw"], now: a.ms("now"))
        case "backup.planRestore":
            return backup.planRestore(section: a["section"], account: a["account"], asClient: a["asClient"] == true) {
                kind, id in
                rows[kind.role == nil ? "account" : "space"][kind.rawValue].elements?.first { $0.id == id }
            }
        case "backup.restoreTarget": return BackupRules.restoreTarget(section: a["section"], context: a["ctx"])
        case "backup.rowCount": return .count(backup.rowCount(a["rows"]))
        case "backup.storageLine": return dates.storageLine(a["facts"])
        case "backup.summarize": return .strings(backup.summarize(a["file"]))
        default: throw FixtureFailure("Unknown operation \(op)")
        }
    }
}
