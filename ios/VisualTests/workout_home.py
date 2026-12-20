"""Export the app and the offline Workout home visual matrix without editing the checkout."""
import shutil
import sys

from navigation import prepare_navigation
from prepare import HERE, replace


def prepare_home(ref):
    dest = prepare_navigation(ref)
    test = dest / "ios/WorkoutGuyUITests/WorkoutHomeVisualTests.swift"
    shutil.copyfile(HERE / test.name, test)
    has_previews = "workout.preview." in (dest / "ios/WorkoutGuy/DaySection.swift").read_text()
    replace(test, "#if WORKOUT_PREVIEWS", "#if true" if has_previews else "#if false")
    marker = "let loaded = try await writer.command(in: shown) { tx in"
    replace(dest / "ios/WorkoutGuy/TrainingModel.swift", marker, """
            if ProcessInfo.processInfo.environment["HOME_TEMPLATE"] == "yes" {
                try await writer.command(in: shown) { tx in
                    let id = try tx.beginDraft(name: DraftSource.builtInName, from: .builtIn,
                        reviewing: tx.programLineup(), TrainingWrite(at: 1800000000000, ids: RandomIDs()))
                    try tx.finishDraft(id, makeActive: true, reviewing: tx.programLineup(),
                        TrainingWrite(at: 1800000000001, ids: RandomIDs()))
                }
            }
            """ + marker)
    return dest


if __name__ == "__main__":
    print(prepare_home(sys.argv[1]))
