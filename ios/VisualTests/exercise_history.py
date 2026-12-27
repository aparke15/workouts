"""Feed identical synthetic sessions to the browser and a disposable app export."""
import json
import sys

from navigation import prepare_navigation
from prepare import HERE, replace

BASE = "f935cf995026a559c33ca9590d2bf8a6e800c9d9"
NOW = 1800000000000
WEEK = 7 * 86400000
NAMES = {
    "squat": ("Back squat", "weight_reps", "8-12"),
    "hold": ("Plank", "time", "30s-60s"),
    "rounds": ("Morning circuit", "interval", "8 min"),
    "long": ("Slow tempo glute bridge with controlled lowering and overhead reach", "reps_only", "8-12"),
    "warm": ("Barbell row", "weight_reps", "8-12"),
}


def seed(state):
    first = NOW - 6 * WEEK
    common = dict(createdAt=first, updatedAt=first)
    program = dict(common, id="block", name="Winter strength", weeks=6, isTemplate=False)
    child = dict(common, programId="block")
    day = dict(child, id="lift", name="A", order=0, type="strength")
    exercises, plans, logs = [], [], []
    for i, (key, (name, metric, goal)) in enumerate(NAMES.items()):
        if state != "list" and key != state:
            continue
        exercise = dict(child, id=key, name=name, metric=metric, dayId="lift", order=i, activeFromWeek=1,
                        defaultSets=3 if key == "squat" else 1, weekSetCounts={}, restSeconds=60, repRange=goal,
                        progression=dict(type="double_progression", unit="kg", increment=2.5))
        if key == "rounds":
            exercise["timer"] = dict(repeat=1, restBetween=0, blocks=[dict(kind="amrap", time=480)])
        exercises.append(exercise)
        for index in range(6):
            week = index + 1
            at = NOW - WEEK * (6 - week) - (i + 1) * 60000
            rows = {
                "squat": [dict(actualWeight=40, actualReps=8, type="warmup"),
                          dict(actualWeight=[75, 80, 82.5, 80, 87.5, 90][index], actualReps=[8, 7, 8, 7, 9, 8][index]),
                          dict(actualWeight=60 + 2.5 * index, actualReps=10, type="drop")],
                "hold": [dict(actualTime=[35, 40, 35, 50, 55, 60][index])],
                "rounds": [dict(actualTime=480, actualReps=[1, 6, 2, 4, 4, 7][index], actualRounds=[3, 3, 4, 4, 5, 5][index])],
                "long": [dict(actualReps=[8, 10, 9, 11, 12, 15][index])],
                "warm": [dict(actualWeight=20, actualReps=6, type="warmup")],
            }[key]
            for n, values in enumerate(rows, 1):
                slot = f"{key}:w{week}:s{n}"
                ids = dict(child, week=week, exerciseId=key)
                plans.append(dict(ids, id=slot, setNumber=n))
                logs.append(dict(ids, id="log-" + slot, setPlanId=slot, done=True,
                                 date=at+n, **values) | {"updatedAt": at+n})
    return dict(programs=[program], days=[day], exercises=exercises, setPlans=plans, setLogs=logs)


def prepare_history(ref):
    before = ref in ("before", BASE)
    dest = prepare_navigation(BASE if before else ref)
    visual = dest / "ios/WorkoutGuyUITests/ExerciseVisualTests.swift"
    tests = (HERE / visual.name).read_text(encoding="utf8")
    assert tests.count("#if EXERCISE_HISTORY") == 2
    visual.write_text(tests.replace("#if EXERCISE_HISTORY", "#if false" if before else "#if true"), encoding="utf8")
    marker = "let loaded = try await writer.command(in: shown) { tx in"
    # The test data is installed only in this isolated export, using real
    # validation and normal production reads. No app fixture switch ships.
    fixtures = json.dumps({key: seed(key) for key in ["list", *NAMES]}, separators=(",", ":"))
    replace(dest / "ios/WorkoutGuy/TrainingModel.swift", marker, '''
            if let key = ProcessInfo.processInfo.environment["HISTORY_SEED"] {
                let fixture = try RecordValue(json: Data(#"''' + fixtures + '''"#.utf8))[key]
                try await writer.command(in: shown) { tx in
                    for kind: RecordKind in [.programs, .days, .exercises, .setPlans, .setLogs] {
                        for row in fixture[kind.rawValue].elements ?? [] {
                            try tx.put(kind, payload: String(decoding: row.jsonData(), as: UTF8.self))
                        }
                    }
                }
            }
            ''' + marker)
    return dest


if __name__ == "__main__":
    if sys.argv[1] == "--seed":
        print(json.dumps({key: seed(key) for key in ["list", *NAMES]}))
    else:
        print(prepare_history(sys.argv[1]))
