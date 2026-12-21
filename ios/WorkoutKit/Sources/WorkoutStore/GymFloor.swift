import Foundation
import WorkoutDomain

public enum PlateSettingsError: Error { case stale }

public struct PlateSettings: Sendable {
    fileprivate let space: ShownSpace
    fileprivate let connection: UUID
    fileprivate let row: RecordValue

    public var unit: String { !row.has("deletedAt") && row["unit"] == "kg" ? "kg" : "lb" }
    /// The account's unit only when one was chosen; new exercises otherwise keep their own default.
    public var explicitUnit: String? {
        guard row.fields != nil, !row.has("deletedAt"), let unit = row["unit"].text, unit == "lb" || unit == "kg"
        else { return nil }
        return unit
    }
    public func plates(_ unit: String) -> PlateSet { .configured(row, unit: unit) }

    public func plates(for exercise: RecordValue) -> PlateSet? {
        guard Equipment.usesBar(exercise), let unit = exercise["progression"]["unit"].text else { return nil }
        return plates(unit).withBar(Equipment.bar(of: exercise), unit: unit)
    }
}

extension WorkoutSession {
    // Distinct even for canonically equivalent IDs imported from web.
    private func tickKey(_ exercise: RecordKey) -> String {
        exercise.units.map(String.init).joined(separator: "-")
    }

    public func ticks(for exercise: RecordKey) -> Set<Int> { warmupTicks?[tickKey(exercise)] ?? [] }

    mutating func toggle(_ step: Int, for exercise: RecordKey) {
        var selected = ticks(for: exercise)
        if !selected.insert(step).inserted { selected.remove(step) }
        if warmupTicks == nil { warmupTicks = [:] }
        let key = tickKey(exercise)
        warmupTicks?[key] = selected.isEmpty ? nil : selected
    }
}

/// Only a reviewed, unlogged result may be discarded by Go to.
/// The target binds the space, revision and reviewed rows. A pull can
/// change either open slot without changing that revision.
public struct IntervalDeparture: Sendable {
    fileprivate let target: WorkoutTarget
    fileprivate let source: WorkoutInterval
    fileprivate let exercise: RecordKey
    fileprivate let destination: RecordKey
}

extension TrainingSnapshot {
    public func intervalDeparture(to exercise: RecordKey) -> IntervalDeparture? {
        guard let target, let source = session?.interval, source.run == nil,
              let day = workout, source.matches(day), day.next?["exerciseId"].key != exercise,
              let plan = day.firstOpenPlan(for: exercise) else { return nil }
        return IntervalDeparture(target: target, source: source, exercise: exercise, destination: plan.id)
    }
}

private extension TrainingDay {
    func firstOpenPlan(for exercise: RecordKey) -> RecordValue? {
        plans.first { $0["exerciseId"].key == exercise && logs[$0.id] == nil }
    }
}

extension StoreCommand {
    public func plateSettings() throws -> PlateSettings {
        try PlateSettings(space: space, connection: db.connectionID, row: settingsRow() ?? .null)
    }

    public func savePlates(_ changes: [String: PlateSet], reviewing review: PlateSettings,
                           _ stamp: TrainingWrite) throws {
        guard review.space == space, review.connection == db.connectionID else { throw StoreError.wrongSpace }
        guard !changes.isEmpty else { return }
        let old = try settingsRow() ?? .null
        guard old.has("deletedAt") == review.row.has("deletedAt") else { throw PlateSettingsError.stale }
        var fields = old.has("deletedAt") ? [:] : old.fields ?? [:]
        var both = fields["plates"]?.fields ?? [:]
        for (unit, set) in changes {
            guard unit == "kg" || unit == "lb" else { throw StoreError.invalidRecord }
            guard old["plates"][unit] == review.row["plates"][unit] else { throw PlateSettingsError.stale }
            var values = both[unit]?.fields ?? [:]
            values["bar"] = .numeric(set.bar)
            values["plates"] = .array(set.plates.map(RecordValue.numeric))
            both[unit] = .object(values)
        }
        fields["plates"] = .object(both)
        fields["id"] = "settings"
        fields["createdAt"] = old.fields?["createdAt"] ?? stamp.time
        fields["updatedAt"] = stamp.time
        try write(.accountSettings, .object(fields))
    }

    private func gymSession(_ target: WorkoutTarget) throws -> WorkoutSession {
        guard target.space == space else { throw StoreError.wrongSpace }
        guard let session = try session(), session.revision == target.revision, session.pausedAt == nil,
              session.interval?.run == nil else { throw WorkoutInputError.staleSet }
        return session
    }

    public func focusExercise(_ exercise: RecordKey, target: WorkoutTarget) throws {
        try focus(exercise, target: target, discarding: nil)
    }

    public func discardIntervalAndFocus(_ review: IntervalDeparture) throws {
        try focus(review.exercise, target: review.target, discarding: review)
    }

    private func focus(_ exercise: RecordKey, target: WorkoutTarget, discarding review: IntervalDeparture?) throws {
        var session = try gymSession(target)
        let day = try session.day(in: workoutProgram(session))
        guard day.supportsPhoneLogging, let selected = day.exercises.first(where: { $0.id == exercise }),
              let plan = day.firstOpenPlan(for: exercise), session.interval == review?.source
        else { throw WorkoutInputError.staleSet }
        if let review {
            guard review.source.matches(day), review.destination == plan.id else { throw WorkoutInputError.staleSet }
            session.interval = nil
        }
        try target.checkSet(plan, exercise: selected, plannedType: SetRules.plannedType(selected, plan: plan, plans: day.plans))
        session.nextExerciseId = try exercise.requireString()
        session.revision = version
        try setActiveSession(JSONEncoder().encode(session))
    }

    public func toggleWarmup(_ index: Int, exercise: RecordKey, steps: [WarmupStep],
                             target: WorkoutTarget) throws {
        var session = try gymSession(target)
        let program = try workoutProgram(session)
        let day = session.day(in: program)
        guard let plan = day.next, plan["exerciseId"].key == exercise,
              let ex = day.exercises.first(where: { $0.id == exercise }),
              let set = try plateSettings().plates(for: ex),
              steps.indices.contains(index), program.warmup(for: ex, in: day, using: set) == steps
        else { throw WorkoutInputError.staleSet }
        try target.checkSet(plan, exercise: ex, plannedType: SetRules.plannedType(ex, plan: plan, plans: day.plans))
        session.toggle(index, for: exercise)
        session.revision = version
        try setActiveSession(JSONEncoder().encode(session))
    }

    /// Change just the load fields of the reviewed exercise. Keep all
    /// other prescription fields, manual overrides and logged history.
    public func editLoad(_ target: WorkoutTarget, exercise: RecordValue, unit: String, bar: String?,
                         startWeight: Double?, _ stamp: TrainingWrite) throws {
        let session = try gymSession(target)
        let day = try session.day(in: workoutProgram(session))
        guard exercise.phoneMetric == .weighted, let plan = day.next, plan["exerciseId"].key == exercise.id,
              day.exercises.contains(exercise), var progression = exercise["progression"].fields
        else { throw WorkoutInputError.staleSet }
        try target.checkSet(plan, exercise: exercise, plannedType: SetRules.plannedType(exercise, plan: plan, plans: day.plans))
        progression["unit"] = .string(unit)
        try revise(.exercises, exercise, stamp) {
            $0["progression"] = .object(progression)
            $0["bar"] = bar.map(RecordValue.string)
            $0["startWeight"] = startWeight.map(RecordValue.numeric)
        }
        try changedStructure(session, stamp, focus: exercise.id)
    }
}
