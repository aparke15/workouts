import XCTest

@testable import WorkoutDomain

/// Only the columns needed by the calendar, time edits and recommendations.
/// Build from initial rows and prior actions, never from the query under test.
struct TrainingInputs {
    var programs, days, exercises, plans, logs, workouts: [JSON]
    var session: (day: JSON, week: JSON, start: Int64)?

    init(initial: JSON) {
        let space = initial["space"]
        programs = space["programs"].elements ?? []
        days = space["days"].elements ?? []
        let pending = Set(initial["pending"].elements ?? [])
        exercises = (space["exercises"].elements ?? []).map { row in
            guard pending.contains(.stringUnits("exercises:" + row.id)), var fields = row.fields else { return row }
            fields["dirty"] = 1
            return .object(fields)
        }
        plans = space["setPlans"].elements ?? []
        logs = space["setLogs"].elements ?? []
        workouts = space["workouts"].elements ?? []
    }

    mutating func observe(_ op: String, _ a: JSON, _ result: JSON, at: Int64) throws {
        switch op {
        case "repo.createProgram":
            programs.append(["id": result, "name": a["input"]["name"]])
        case "repo.addDay":
            days.append(["id": result, "name": a["name"], "programId": a["programId"]])
        case "oneOff.startOneOff":
            if !programs.contains(where: { $0.id == SlotID.oneOffs }) {
                programs.append(["id": .stringUnits(SlotID.oneOffs), "name": "one-off"])
            }
            let name = try a["input"].requiredString("name").trimmingCharacters(in: .whitespacesAndNewlines)
            days.append([
                "id": result, "name": .string(name.isEmpty ? "workout" : name),
                "programId": .stringUnits(SlotID.oneOffs),
            ])
            session = (result, 1, at)
        case "repo.addExercise":
            var ex = try XCTUnwrap(a["input"].fields)
            ex["id"] = result
            ex["dayId"] = a["dayId"]
            ex["programId"] = days.first { $0["id"] == a["dayId"] }?["programId"]
            exercises.append(.object(ex))
        case "swap.quickSwap":
            if let ex = exercises.first(where: { $0["id"] == a["exerciseId"] }) {
                exercises.append(["id": result, "dayId": ex["dayId"], "programId": ex["programId"]])
            }
        case "workout.startWorkout": session = (a["dayId"], a["week"], at)
        case "workout.finishWorkout":
            if result != .null {
                workouts.append(result)
                session = nil
            }
        case "workout.deleteWorkout": workouts.removeAll { $0["id"] == a["id"] }
        case "workout.discardWorkout":
            if let session {
                let ids = Set(exercises.filter { $0["dayId"] == session.day }.map { $0["id"] })
                logs.removeAll {
                    ids.contains($0["exerciseId"]) && $0["week"] == session.week
                        && ($0["date"].int ?? 0) >= session.start
                }
            }
            session = nil
        case "repo.logSet", "stats.logSetWithOutcome":
            let id = try a.requiredString("planId")
            // Existing plans may have non-slot IDs. Newly added exercises in
            // these projections use the deterministic week/set slot.
            let plan = plans.first { $0["id"] == .string(id) }
            let slot = id.wholeMatch(of: /(.+):w([0-9]+):s[0-9]+/)
            let exID = plan?["exerciseId"] ?? slot.map { JSON.string(String($0.1)) }
            guard let exID, let ex = exercises.first(where: { $0["id"] == exID }),
                let week = plan?["week"].int ?? slot.flatMap({ Int($0.2) })
            else { return }
            let previous = logs.firstIndex { $0["setPlanId"] == a["planId"] }
            var fields: JSON.Fields = [
                "exerciseId": ex["id"], "programId": ex["programId"], "week": .count(week),
                "setPlanId": a["planId"], "date": previous.map { logs[$0]["date"] } ?? .integer(at),
                "done": a.fields?["done"] ?? true,
            ]
            fields["actualWeight"] = a["actual"].fields?["weight"]
            fields["actualReps"] = a["actual"].fields?["reps"]
            fields["type"] = a["actual"].fields?["type"]
            if let previous { logs[previous] = .object(fields) } else { logs.append(.object(fields)) }
        default: break
        }
    }

    mutating func edit(_ args: JSON, at: Int64) throws -> JSON {
        guard let i = workouts.firstIndex(where: { $0["id"] == args["id"] && $0.live }) else {
            throw DomainError("that workout is gone")
        }
        let times = try workouts[i].times.applying(args["change"])
        if let problem = times.problem(at: Double(at)) { throw DomainError(problem) }
        var fields = try XCTUnwrap(workouts[i].fields)
        fields.merge(times.fields) { _, new in new }
        fields["updatedAt"] = .integer(at)
        workouts[i] = .object(fields)
        return workouts[i]
    }

    func calendar(_ dates: LocalDates) -> JSON {
        let groups = dates.trainingByDay(
            programs: programs, days: days, exercises: exercises, workouts: workouts, logs: logs)
        return .array(groups.map { .array([.string($0.0), .array($0.1)]) })
    }

    func recommendations(_ args: JSON) -> JSON {
        let source = exercises.filter { $0.live && $0["programId"] == args["sourceId"] }
        let finished = exercises.filter { $0["programId"] == args["finishedId"] }
        return .array(Recommendations.forProgram(days: days, source: source, finished: finished, logs: logs))
    }
}
