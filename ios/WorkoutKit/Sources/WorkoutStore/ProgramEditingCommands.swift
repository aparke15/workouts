import WorkoutDomain

extension StoreCommand {
    public func programEdit(_ id: RecordKey, reviewing review: ProgramLineup) throws -> ProgramEdit {
        guard space.owner == .anonymous, space.id == ShownSpace.local.id else { throw StoreError.wrongSpace }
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
        let current = try programEdit(edit.id, reviewing: edit.review)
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
        var program = edit.original
        if edit.type != edit.initialType, program["draft"] != true {
            try changeProgram(edit.id, action: .changeType(edit.type), reviewing: edit.review,
                              confirmed: confirmed, stamp)
            guard let changed = try liveRows(.programs, program: edit.id).first else {
                throw ProgramScheduleError.stale
            }
            program = changed
        }
        try updateEditedRow(.programs, program, name: edit.name, notes: edit.notes, stamp) { fields in
            if edit.type != edit.initialType { fields["type"] = .string(edit.type.rawValue) }
            if edit.tags != current.tags {
                fields["tags"] = edit.tags.isEmpty ? nil : .array(edit.tags.map(RecordValue.stringUnits))
            }
            if total != edit.initialWeeks { fields["weeks"] = .integer(Int64(total)) }
            if case .addCycles = edit.length { fields["cycleWeeks"] = .integer(Int64(edit.cycle)) }
        }

        var regenerateGoals = total != edit.initialWeeks
        let before = current.days.filter { !$0.removed }.map(\.id)
        let after = edit.days.filter { !$0.removed }.map(\.id)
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
                    if before != after { fields["order"] = .integer(Int64(order)) }
                    fields["type"] = .string(day.type.rawValue)
                }
                if day.wasRemoved { regenerateGoals = true }
                if try saveExercises(day, stamp) { regenerateGoals = true }
            } else {
                guard let name = ProgramCopyName(day.name) else { throw ProgramScheduleError.invalidAction }
                let newDay = stamp.newRow(["programId": program["id"], "name": .string(name.trimmed),
                    "type": .string(day.type.rawValue), "notes": .string(day.notes), "order": .integer(Int64(order))])
                try insert(.days, newDay)
            }
        }

        if total > edit.initialWeeks {
            // Include live one-workout substitutions and replaced rows just
            // as loadProgram does, without reordering them in the editor.
            for exercise in try trainingProgram(edit.id).progress.exercises {
                let recipe = exercise["weekSetCounts"]
                let counts = edit.length.extending(recipe, from: edit.initialWeeks, through: total, cycle: edit.cycle)
                if counts != recipe { try revise(.exercises, exercise, stamp) { $0["weekSetCounts"] = counts } }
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

    private func updateEditedRow(_ kind: RecordKind, _ row: RecordValue, name: String, notes: String,
                                 _ stamp: TrainingWrite, change: (inout RecordValue.Fields) -> Void) throws {
        guard var fields = row.fields else { throw StoreError.invalidRecord }
        if name != (row["name"].text ?? ""), let title = ProgramCopyName(name) {
            fields["name"] = .string(title.trimmed)
        }
        if notes != (row["notes"].text ?? "") { fields["notes"] = .string(notes) }
        change(&fields)
        guard fields != row.fields else { return }
        fields["updatedAt"] = stamp.version(after: row["updatedAt"])
        try write(kind, .object(fields))
    }

    private func saveExercises(_ day: ProgramEdit.Day, _ stamp: TrainingWrite) throws -> Bool {
        let before = day.rows.filter { $0["deletedAt"] == .null && $0["replacedById"] == .null }
        guard before != day.exercises else { return false }
        let shown = Set(day.exercises.map(\.id))
        for row in before where !shown.contains(row.id) {
            try revise(.exercises, row, stamp) { $0["deletedAt"] = stamp.time }
        }
        let reordered = day.rows.filter { shown.contains($0.id) } != day.exercises
        var restored = false
        for (position, row) in day.exercises.enumerated() {
            let restoring = row["deletedAt"] != .null
            let moved = reordered && row["order"].number != Double(position)
            guard restoring || moved else { continue }
            try revise(.exercises, row, stamp) { fields in
                if restoring { fields["deletedAt"] = nil }
                if moved { fields["order"] = .integer(Int64(position)) }
            }
            if restoring { restored = true }
        }
        return restored
    }
}
