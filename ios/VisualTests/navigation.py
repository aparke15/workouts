"""Prepare a navigation-only overlay in an isolated export."""
import shutil
import sys

from prepare import HERE, export_tree, replace

BASE = "97736fd3102afcf42727d980a519ba4b6c0792f9"


def prepare_navigation(ref):
    before = ref == "before"
    dest = export_tree(BASE if before else ref, "navigation")
    tests = dest / "ios/WorkoutGuyUITests"
    visual = tests / "NavigationVisualTests.swift"
    shutil.copyfile(HERE / visual.name, visual)
    shutil.copyfile(HERE.parent / "WorkoutGuyUITests/ControlsFixture.swift", tests / "ControlsFixture.swift")
    source = visual.read_text(encoding="utf8")
    has_map = (dest / "ios/WorkoutGuy/MuscleMapView.swift").exists()
    source = source.replace("#if MUSCLE_MAP", "#if true" if has_map else "#if false")
    visual.write_text(source.replace("#if NAVIGATION_BASELINE", "#if true" if before else "#if false"),
                      encoding="utf8")
    root = dest / "ios/WorkoutGuy/WorkoutGuyApp.swift"
    replace(root, "checkingLaunch = TrainingDebug.checkOfflineLaunch()", """
        UIView.setAnimationsEnabled(false)
        checkingLaunch = TrainingDebug.checkOfflineLaunch()""")
    replace(root, ".environment(model)", """.environment(model)
            .preferredColorScheme(ProcessInfo.processInfo.environment["NAVIGATION_MODE"] == "light" ? .light : .dark)
            .scrollIndicators(.hidden)
            .transaction { $0.disablesAnimations = true }""")
    return dest


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 ios/VisualTests/navigation.py before|HEAD|<candidate commit>")
    print(prepare_navigation(sys.argv[1]))
