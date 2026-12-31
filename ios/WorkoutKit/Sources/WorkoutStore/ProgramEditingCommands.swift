import WorkoutDomain

extension StoreCommand {
    public func programEdit(_ id: RecordKey, reviewing review: ProgramLineup) throws -> ProgramEdit {
        try checkMayEdit()
        return try reviewedEdit(id, reviewing: review)
    }

    /// Web `addCycles`, once. The only change a client may make to a program:
    /// the server takes a longer length and the copied set counts from them.
    public func addProgramCycle(_ id: RecordKey, reviewing review: ProgramLineup, _ write: TrainingWrite) throws {
        var edit = try reviewedEdit(id, reviewing: review)
        guard edit.maxCycles > 0 else { throw ProgramScheduleError.invalidAction }
        edit.length = .addCycles(1)
        try commitEdit(edit, confirmed: false, write)
    }

    private func reviewedEdit(_ id: RecordKey, reviewing review: ProgramLineup) throws -> ProgramEdit {
        try checkTrainingSpace()
        try checkSetup(review)
        guard let program = try liveRows(.programs, program: id).first,
              program["isTemplate"] != true, id != SlotID.oneOffs else { throw ProgramScheduleError.invalidAction }
        if program["draft"] == true {
            try checkDraft(id, reviewing: review)
        } else {
            guard let entry = review.schedule.entry(id), entry.status != .ended,
                  try programSchedule() == review.schedule else { throw ProgramScheduleError.invalidAction }
        }
        // A sync deletion marker can be only an ID and a timestamp. Offer
        // recovery only for complete, valid rows owned by this program.
        func restorable(_ row: RecordValue, _ kind: RecordKind) -> Bool {
            guard row["programId"].key == id, var fields = row.fields else { return false }
            fields["deletedAt"] = nil
            return kind.isValid(.object(fields))
        }
        let exercises = try programRows(.exercises, program: id, includeDeleted: true).filter {
            $0["swapOf"] == .null && restorable($0, .exercises)
        }
        let grouped = Dictionary(grouping: exercises) { $0["dayId"].key }
        let days = try programRows(.days, program: id, includeDeleted: true)
            .filter { restorable($0, .days) }
            .sorted { ($0["order"].number ?? 0) < ($1["order"].number ?? 0) }
            .map { ProgramEdit.Day($0, exercises: grouped[$0.id] ?? []) }
        return ProgramEdit(review: review, program: program, days: days)
    }

    public func saveProgramEdit(_ edit: ProgramEdit, confirmed: Bool = false, _ write: TrainingWrite) throws {
        try checkMayEdit()
        try commitEdit(edit, confirmed: confirmed, write)
    }

    private func commitEdit(_ edit: ProgramEdit, confirmed: Bool, _ write: TrainingWrite) throws {
        let current = try reviewedEdit(edit.id, reviewing: edit.review)
        guard current.original == edit.original, current.days == edit.originalDays else {
            throw ProgramScheduleError.stale
        }
        guard edit.valid, let total = edit.weeks else { throw ProgramScheduleError.invalidAction }
        guard confirmed || !edit.requiresConfirmation else { throw ProgramScheduleError.needsConfirmation }
        guard edit.hasChanges else { return }

        // The order is editable. The day IDs and the exercises belonging to
        // each day are fixed by the reviewed snapshot, even across retries.
        var expected = Dictionary(uniqueKeysWithValues: current.days.map { ($0.id, $0) })
        guard Set(edit.days.map(\.id)).count == edit.days.count else { throw ProgramScheduleError.invalidAction }
        for day in edit.days where !day.isNew {
            guard let old = expected.removeValue(forKey: day.id), old.original == day.original,
                  old.rows == day.rows else { throw ProgramScheduleError.invalidAction }
        }
        guard expected.isEmpty else { throw ProgramScheduleError.invalidAction }

        let stamp = write.draftEdit
        // The week the person saw, before removing a day or a restored exercise moves it.
        let currentWeek = try trainingProgram(edit.id).progress.currentWeek
        var program = edit.original
        if edit.type != edit.initialType, program["draft"] != true {
            try changeProgram(edit.id, action: .changeType(edit.type), reviewing: edit.review,
                              confirmed: confirmed, stamp)
            guard let changed = try liveRows(.programs, program: edit.id).first else {
                throw ProgramScheduleError.stale
            }
            program = changed
        }
        // A type change may already have stamped the program in this
        // transaction. Advance once from the reviewed version in either case.
        try updateEditedRow(.programs, program, name: edit.name, notes: edit.notes, stamp,
                            previousVersion: edit.original["updatedAt"]) { fields in
            if edit.type != edit.initialType { fields["type"] = .string(edit.type.rawValue) }
            if edit.tags != current.tags {
                fields["tags"] = edit.tags.isEmpty ? nil : .array(edit.tags.map(RecordValue.stringUnits))
            }
            if total != edit.initialWeeks { fields["weeks"] = .integer(Int64(total)) }
            if case .addCycles = edit.length { fields["cycleWeeks"] = .integer(Int64(edit.cycle)) }
        }

        var regenerateGoals = total != edit.initialWeeks
        // Removing a day leaves its order free for restoration. Renumber
        // only when the user actually changes the order or inserts mid-list.
        let visible = edit.days.filter { !$0.removed }
        let saved = Set(visible.filter { !$0.isNew }.map(\.id))
        let before = current.days.filter { saved.contains($0.id) }.map(\.id)
        let added = visible.filter(\.isNew).map(\.id)
        let reordered = before + added != visible.map(\.id)
        var nextOrder = (current.days.compactMap { $0.original?["order"].number }.max() ?? -1) + 1
        var reserved = Set<RecordKey>()
        if !added.isEmpty {
            for kind in [RecordKind.exercises, .workouts] {
                let rows = try programRows(kind, program: edit.id, includeDeleted: true)
                reserved.formUnion(rows.compactMap { $0["dayId"].key })
            }
        }
        var order = 0
        for day in edit.days {
            try Task.checkCancellation()
            if day.removed {
                if let row = day.original, !day.wasRemoved {
                    try revise(.days, row, stamp) { $0["deletedAt"] = stamp.time }
                }
                continue
            }
            defer { order += 1 }
            if let row = day.original {
                try updateEditedRow(.days, row, name: day.name, notes: day.notes, stamp) { fields in
                    if day.wasRemoved { fields["deletedAt"] = nil }
                    if reordered { fields["order"] = .integer(Int64(order)) }
                    fields["type"] = .string(day.type.rawValue)
                }
                if day.wasRemoved { regenerateGoals = true }
                if try saveExercises(day, currentWeek: currentWeek, stamp) { regenerateGoals = true }
            } else {
                guard let name = ProgramCopyName(day.name) else { throw ProgramScheduleError.invalidAction }
                let newDay = stamp.newRow(["programId": program["id"], "name": .string(name.trimmed),
                    "type": .string(day.type.rawValue), "notes": .string(day.notes),
                    "order": reordered ? .integer(Int64(order)) : .numeric(nextOrder)])
                // A missing day may still be referenced by imported history.
                guard !reserved.contains(newDay.id) else { throw StoreError.invalidRecord }
                try insert(.days, newDay)
                nextOrder += 1
            }
        }

        if total > edit.initialWeeks {
            // Include live one-workout substitutions and replaced rows just
            // as loadProgram does, without reordering them in the editor.
            let versions = Dictionary(uniqueKeysWithValues: edit.originalDays.flatMap(\.rows).map {
                ($0.id, $0["updatedAt"])
            })
            for exercise in try trainingProgram(edit.id).progress.exercises {
                let recipe = exercise["weekSetCounts"]
                let counts = edit.length.extending(recipe, from: edit.initialWeeks, through: total, cycle: edit.cycle)
                if counts != recipe {
                    try updateEditedRow(.exercises, exercise, stamp, previousVersion: versions[exercise.id]) {
                        $0["weekSetCounts"] = counts
                    }
                }
            }
        }
        if regenerateGoals {
            var remaining = try checkBackupRowCounts()
            var loggedSlots: Set<RecordKey>?
            _ = try regenerate(edit.id, stamp, asClient: false, loggedSlots: &loggedSlots, protectForeignSlots: true) {
                guard remaining > 0 else { throw PhoneBackupError.tooManyRows(.space) }
                remaining -= 1
            }
        }
        try checkDraftBackup(write)
    }

    private func updateEditedRow(_ kind: RecordKind, _ row: RecordValue, name: String? = nil, notes: String? = nil,
                                 _ stamp: TrainingWrite, previousVersion: RecordValue? = nil,
                                 change: (inout RecordValue.Fields) -> Void) throws {
        guard var fields = row.fields else { throw StoreError.invalidRecord }
        if let name, name != (row["name"].text ?? ""), let title = ProgramCopyName(name) {
            fields["name"] = .string(title.trimmed)
        }
        if let notes, notes != (row["notes"].text ?? "") { fields["notes"] = .string(notes) }
        change(&fields)
        guard fields != row.fields else { return }
        fields["updatedAt"] = stamp.version(after: previousVersion ?? row["updatedAt"])
        try write(kind, .object(fields))
    }

    private func saveExercises(_ day: ProgramEdit.Day, currentWeek: Int, _ stamp: TrainingWrite) throws -> Bool {
        let before = day.rows.filter { $0["deletedAt"] == .null && $0["replacedById"] == .null }
        guard before != day.exercises else { return false }
        let shown = Set(day.exercises.map(\.id))
        for row in before where !shown.contains(row.id) {
            try revise(.exercises, row, stamp) { $0["deletedAt"] = stamp.time }
        }
        let originals = Dictionary(uniqueKeysWithValues: day.rows.map { ($0.id, $0) })
        let reordered = day.rows.map(\.id).filter(shown.contains) != day.exercises.map(\.id)
        var regenerates = false
        for (position, row) in day.exercises.enumerated() {
            let restoring = row["deletedAt"] != .null
            let moved = reordered && row["order"].number != Double(position)
            guard let original = originals[row.id] else { throw ProgramScheduleError.invalidAction }
            let edited = row != original
            guard restoring || moved || edited else { continue }
            try revise(.exercises, row, stamp) { fields in
                if edited {
                    fields["weekSetCounts"] = ExerciseEdit.weekSetCounts(of: original, editedTo: row,
                                                                         currentWeek: currentWeek)
                }
                if restoring { fields["deletedAt"] = nil }
                if moved { fields["order"] = .integer(Int64(position)) }
            }
            if restoring || edited { regenerates = true }
        }
        return regenerates
    }
}
