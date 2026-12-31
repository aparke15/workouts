import Foundation

/// Web `updateExercise`: the exercise form sends every field, and one that's missing is cleared.
/// Order, weeks, superset, swap links and fields from a newer version stay.
public enum ExerciseEdit {
    /// What the form decides, for a new exercise too.
    package static let fields: [RecordKey] = [
        "name", "metric", "repRange", "defaultSets", "startWeight", "progression",
        "restSeconds", "perSide", "lastSet", "notes", "timer", "bar",
    ]

    /// Only the fields this way of logging uses.
    package static func input(_ input: RecordValue) -> RecordValue.Fields {
        var result = RecordValue.Fields()
        for key in fields { result[key] = input.fields?[key] }
        if input.phoneMetric != .weighted {
            result["startWeight"] = nil
            result["bar"] = nil
        }
        if input.phoneMetric == .interval {
            result["lastSet"] = nil
            result["perSide"] = nil
        }
        return result
    }

    public static func applying(_ input: RecordValue, to exercise: RecordValue) -> RecordValue {
        var row = exercise.fields ?? [:]
        let input = Self.input(input)
        for key in fields { row[key] = input[key] }
        // The web form spreads the old progression, so keep fields it doesn't show.
        if var progression = exercise["progression"].fields, let new = input["progression"]?.fields {
            progression.merge(new) { _, new in new }
            row["progression"] = .object(progression)
        }
        return .object(row)
    }

    /// A new number of sets applies from the current week on, so counts for those weeks go.
    package static func weekSetCounts(of original: RecordValue, editedTo edited: RecordValue,
                                      currentWeek: Int) -> RecordValue {
        let counts = original["weekSetCounts"]
        guard edited["defaultSets"] != original["defaultSets"], let fields = counts.fields else { return counts }
        // Web compares Number(key), so a legacy "02" is also week 2.
        return .object(fields.filter { key, _ in
            guard let text = key.string?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return text.isEmpty || (Double(text) ?? .infinity) < Double(currentWeek)
        })
    }
}
