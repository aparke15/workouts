import Foundation
import WorkoutDomain

/// The editor owns a value copy. Save submits the exact reviewed lineup and
/// checks membership again before writing anything to the local space.
public struct ProgramEdit: Sendable {
    public enum DayType: String, CaseIterable, Sendable { case strength, cardio }

    public struct Day: Identifiable, Equatable, Sendable {
        public let id: RecordKey
        let original: RecordValue?
        let rows: [RecordValue]
        public var name, notes: String
        public var type: DayType
        public var removed: Bool
        public private(set) var exercises: [RecordValue]
        /// Exercises changed in the form, so archiving one and restoring it keeps the change.
        private var edited = [RecordKey: RecordValue]()
        public var isNew: Bool { original == nil }
        public var wasRemoved: Bool { original?["deletedAt"].number != nil }

        init(_ row: RecordValue?, exercises: [RecordValue], defaultType: DayType = .strength) {
            original = row
            id = row?.id ?? RecordKey(UUID().uuidString)
            name = row?["name"].text ?? ""
            notes = row?["notes"].text ?? ""
            type = row?["type"].text.flatMap(DayType.init) ?? defaultType
            removed = row?["deletedAt"].number != nil
            rows = exercises.sorted { ($0["order"].number ?? 0) < ($1["order"].number ?? 0) }
            self.exercises = rows.filter { $0["deletedAt"] == .null && $0["replacedById"] == .null }
        }

        public var archived: [RecordValue] {
            let shown = Set(exercises.map(\.id))
            return rows.filter { !shown.contains($0.id) }.map { edited[$0.id] ?? $0 }
        }

        public mutating func moveExercise(_ id: RecordKey, to index: Int) {
            guard let old = exercises.firstIndex(where: { $0.id == id }), exercises.indices.contains(index) else { return }
            let row = exercises.remove(at: old)
            exercises.insert(row, at: index)
        }

        /// The exercise form's values, staged like every other change until Save.
        public mutating func edit(_ id: RecordKey, _ input: RecordValue) {
            guard let index = exercises.firstIndex(where: { $0.id == id }) else { return }
            let row = ExerciseEdit.applying(input, to: exercises[index])
            exercises[index] = row
            edited[id] = rows.contains(row) ? nil : row
        }

        public mutating func archive(_ id: RecordKey) {
            exercises.removeAll { $0.id == id }
        }

        public mutating func restore(_ id: RecordKey) {
            // A permanently replaced exercise belongs to its original
            // historical weeks. Only a deliberate archive can be reversed.
            guard let row = archived.first(where: { $0.id == id }), row["replacedById"] == .null else { return }
            let following = Set(rows.drop { $0.id != id }.dropFirst().map(\.id))
            let index = exercises.firstIndex { following.contains($0.id) } ?? exercises.count
            exercises.insert(row, at: index)
        }

        public var valid: Bool {
            removed || (ProgramEdit.validName(name, original: original) && notes.utf16.count <= Limits.notes)
        }
    }

    let review: ProgramLineup
    let original: RecordValue
    let originalDays: [Day]
    public var name, notes: String
    public var type: ProgramType
    public var days: [Day]
    public var length: ProgramLength
    public private(set) var tags: [RecordKey]

    public var id: RecordKey { original.id }
    public var initialWeeks: Int { original["weeks"].int ?? 1 }
    public var cycle: Int { original["cycleWeeks"].int ?? initialWeeks }
    public var weeks: Int? { length.total(from: initialWeeks, cycle: cycle) }
    public var maxCycles: Int { (Limits.weeks - initialWeeks) / cycle }
    public var initialType: ProgramType { original["type"].text.flatMap(ProgramType.init) ?? .strength }

    init(review: ProgramLineup, program: RecordValue, days: [Day]) {
        self.review = review
        original = program
        name = program["name"].text ?? ""
        notes = program["notes"].text ?? ""
        type = program["type"].text.flatMap(ProgramType.init) ?? .strength
        length = .weeks(program["weeks"].int ?? 1)
        tags = program["tags"].elements?.compactMap(\.key) ?? []
        originalDays = days
        self.days = days
    }

    public mutating func addDay() {
        days.append(Day(nil, exercises: [], defaultType: type == .cardio ? .cardio : .strength))
    }

    public mutating func addTag(_ text: String) {
        guard tags.count < Limits.tags, let key = ProgramTags.clean([text]).first,
              key.string != nil, !tags.contains(key) else { return }
        tags.append(key)
    }

    public mutating func removeTag(_ key: RecordKey) { tags.removeAll { $0 == key } }

    public var displaced: [ProgramEntry] {
        guard type != initialType else { return [] }
        return (try? review.schedule.transition(.changeType(type), for: id))?.displaced ?? []
    }

    public var removedDays: Int { days.filter { !$0.isNew && !$0.wasRemoved && $0.removed }.count }
    public var archivedExercises: Int {
        days.filter { !$0.removed }.reduce(0) { count, day in
            count + day.archived.filter { $0["deletedAt"] == .null && $0["replacedById"] == .null }.count
        }
    }

    public var requiresConfirmation: Bool {
        (weeks ?? initialWeeks) < initialWeeks || !displaced.isEmpty || removedDays > 0 || archivedExercises > 0
    }

    public var hasChanges: Bool {
        name != (original["name"].text ?? "") || notes != (original["notes"].text ?? "") ||
            type != initialType || weeks != initialWeeks ||
            days.filter { !$0.removed } != originalDays.filter { !$0.removed } ||
            tags != (original["tags"].elements?.compactMap(\.key) ?? [])
    }

    public var valid: Bool {
        Self.validName(name, original: original) && notes.utf16.count <= Limits.notes &&
            weeks != nil && days.allSatisfy(\.valid)
    }

    static func validName(_ value: String, original: RecordValue?) -> Bool {
        // Legacy files may have untitled rows. Preserve them on unrelated edits.
        if let original, value == (original["name"].text ?? "") { return true }
        guard let title = ProgramCopyName(value) else { return false }
        return title.trimmed.utf16.count <= Limits.name
    }
}
