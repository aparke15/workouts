import Foundation
import WorkoutDomain

extension StoreCommand {
    /// Compare a newly committed set with earlier local days, not earlier
    /// sets today. Read only programs containing this lift, including retired
    /// exercises that still own history. Never re-score an edit or a skip.
    public func achievements(for log: RecordValue, dates: LocalDates) throws -> [ExerciseMeasure] {
        try checkReadable()
        guard log["done"] == true, log["type"] != "warmup", let time = log["date"].number,
              let program = log["programId"].key, let id = log["exerciseId"].key else { return [] }
        let exercises = try historyRows(.exercises)
        guard let current = exercises.first(where: { $0.id == id && $0["programId"].key == program }),
              let key = current.historyKey else { return [] }
        let matches = exercises.filter { $0.historyKey == key }
        let programs = Set(matches.compactMap { $0["programId"].key })
        let live = Dictionary(uniqueKeysWithValues: try historyRows(.programs).compactMap { row -> (RecordKey, RecordValue)? in
            guard programs.contains(row.id), row["isTemplate"] == false, !row.has("deletedAt") else { return nil }
            return (row.id, row)
        })
        guard live[program] != nil else { return [] }
        let ids = Set(matches.map(\.id))
        var logs = [RecordValue]()
        for programID in live.keys {
            logs += try liveRows(.setLogs, program: programID).filter { $0["exerciseId"].key.map(ids.contains) == true }
        }
        let start = dates.calendar.startOfDay(for: Date(timeIntervalSince1970: time / 1000)).timeIntervalSince1970 * 1000
        // Resolve duplicates before applying the date cutoff. A newer skip
        // today cannot expose a superseded set from yesterday.
        let winners = RepsHistory.completedLogs(logs.sorted { $0.id < $1.id }, programs: Set(live.keys))
        guard winners.contains(log) else { return [] }
        let earlier = winners.filter { ($0["date"].number ?? time) < start }
        let past = RepsHistory.histories(live: live, exercises: matches, winners: earlier).first
        return past?.achievements(for: log, exercise: current) ?? []
    }
}

private extension RecordValue {
    var historyKey: RecordKey? {
        guard let name = self["name"].text, let metric = self["metric"].text else { return nil }
        return RepsHistory.key(name, metric: metric)
    }
}
