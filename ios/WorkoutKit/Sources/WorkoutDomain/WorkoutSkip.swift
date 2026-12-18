/// Classification uses the winning logs, including work on a set since
/// removed from the plan. Empty days aren't skipped workouts.
public enum WorkoutSkipState: Sendable, Equatable {
    case unavailable
    case open(started: Bool)
    case done
    case skipped(canReopen: Bool)
}

extension ProgramProgress {
    public func canUnskip(week: Int) -> Bool {
        !logs.contains { ($0["week"].int ?? 0) > week }
    }

    public func skipState(day: RecordKey, week: Int) -> WorkoutSkipState {
        guard week > 0, week <= weeks, days.contains(where: { $0.id == day }),
              !plansFor(day: day, week: week).isEmpty else { return .unavailable }
        let ids = Set(exercises.filter { $0["dayId"].key == day }.map { $0["id"] })
        let started = logs.contains {
            $0["week"].int == week && $0["done"] == true && ids.contains($0["exerciseId"])
        }
        if complete(day: day, week: week) {
            return started ? .done : .skipped(canReopen: canUnskip(week: week))
        }
        return week == currentWeek ? .open(started: started) : .unavailable
    }
}
