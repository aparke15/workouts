"""Progress-only captures from an isolated export. No app fixture switches."""
import sys
from navigation import prepare_navigation
from prepare import HERE, replace

BASE = "435df348ef43c2b99729bb8ef9c7235b46209778"


def prepare_weekly(ref):
    before = ref == "before"
    dest = prepare_navigation(BASE if before else ref)
    test = dest / "ios/WorkoutGuyUITests/WeeklyVisualTests.swift"
    source = (HERE / test.name).read_text(encoding="utf8")
    test.write_text(source.replace("#if WEEKLY_CHART", "#if false" if before else "#if true"), encoding="utf8")

    # Add older sessions only to the multiweek visual fixture, after reading
    # the real one-off and before either revision computes its history.
    store = dest / "ios/WorkoutKit/Sources/WorkoutStore/WorkoutHistory.swift"
    replace(store, "let workouts = try historyRows(.workouts)", "var workouts = try historyRows(.workouts)")
    replace(store, ", logs = try historyRows(.setLogs)", """
        var logs = try historyRows(.setLogs)
        if ProcessInfo.processInfo.environment["WEEKLY_HISTORY"] == "1",
           let workout = workouts.first?.fields, let log = logs.first?.fields {
            for (offset, count) in [2, 3, 1, 0, 2, 4, 3, 2, 0, 1, 2].enumerated() {
                for index in 0..<count {
                    let id = "past-\\(offset)-\\(index)"
                    let end = Int64(1800000000000) - Int64((offset + 1) * 7 + index) * 86400000
                    let duration = Int64(20 + index * 5) * 60000
                    var w = workout
                    w["id"] = .string(id)
                    w["startedAt"] = .integer(end - duration)
                    w["endedAt"] = .integer(end)
                    w["activeMs"] = .integer(duration)
                    workouts.append(.object(w))
                    for n in 1...3 {
                        var l = log
                        l["id"] = .string(id + "-\\(n)")
                        l["setPlanId"] = l["id"]
                        l["date"] = .integer(end)
                        logs.append(.object(l))
                    }
                }
            }
        }""")
    return dest


if __name__ == "__main__":
    print(prepare_weekly(sys.argv[1]))
