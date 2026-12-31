"""Build an isolated screenshot source tree, never patch a working checkout."""
import io
import shutil
import tarfile
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
BASE = "42141276eabbbd7725d044a28df6a4ec4868120f"


def replace(path, old, new):
    source = path.read_text(encoding="utf-8")
    if source.count(old) != 1:
        raise ValueError(f"Expected one overlay anchor {old!r} in {path}")
    path.write_text(source.replace(old, new), encoding="utf-8")


def export_tree(ref, prefix):
    sha = subprocess.check_output(
        ["git", "rev-parse", "--verify", f"{ref}^{{commit}}"], cwd=ROOT, text=True
    ).strip()
    archive = subprocess.check_output(["git", "archive", "--format=tar", sha], cwd=ROOT)
    dest = Path(tempfile.mkdtemp(prefix=f"{prefix}-{sha[:12]}-"))
    # SwiftPM has two directory symlinks for fixtures. Materialize them in
    # the disposable export even on hosts without symlink privileges.
    with tarfile.open(fileobj=io.BytesIO(archive)) as tree:
        tree.extractall(dest, members=[m for m in tree if not m.issym()], filter="data")
        for link in (m for m in tree if m.issym()):
            path = dest / link.name
            target = (path.parent / link.linkname).resolve()
            target.relative_to(dest.resolve())
            shutil.copytree(target, path)
    return dest


def copy_controls_fixture(tests):
    # Older baselines lack the settlesOnScreen() helper used by ControlsFixture.
    for name in ("ControlsFixture.swift", "WorkoutHomeTests.swift"):
        shutil.copyfile(HERE.parent / "WorkoutGuyUITests" / name, tests / name)


def prepare(ref):
    dest = export_tree(ref, "controls")
    tests = dest / "ios/WorkoutGuyUITests"
    shutil.copyfile(HERE / "ControlsVisualTests.swift", tests / "ControlsVisualTests.swift")
    copy_controls_fixture(tests)
    app = dest / "ios/WorkoutGuy"
    root = app / "WorkoutGuyApp.swift"
    replace(root, "checkingLaunch = TrainingDebug.checkOfflineLaunch()", """
        UIView.setAnimationsEnabled(false)
        checkingLaunch = TrainingDebug.checkOfflineLaunch()""")
    replace(root, ".environment(model)", """.environment(model)
            .preferredColorScheme(ProcessInfo.processInfo.environment["CONTROLS_MODE"] == "light" ? .light : .dark)
            .transaction { $0.disablesAnimations = true }""")
    workout = app / "WorkoutView.swift"
    # The session title replaced the global brand row in the active logger.
    title = workout if 'accessibilityIdentifier("home.title")' in workout.read_text(encoding="utf-8") else root
    replace(title, '.accessibilityIdentifier("home.title")', """.accessibilityIdentifier("home.title")
                            .onTapGesture {
                                NotificationCenter.default.post(name: .init("controls.scroll"), object: nil)
                            }""")
    replace(workout, "        List {", "        ScrollViewReader { scroll in\n        List {")
    # The keyboard's Done button. Older baselines used the system's bar for it.
    toolbar = ".keyboardDone(above: logRow?.minY, editing: $editing)"
    if toolbar not in workout.read_text(encoding="utf-8"):
        toolbar = ".toolbar { ToolbarItem(placement: .keyboard) { DismissKeyboard() } }"
    # The transient scroll indicator fades independently of UIKit animations.
    replace(workout, toolbar, toolbar + """
        .scrollIndicators(.hidden)
        .onReceive(NotificationCenter.default.publisher(for: .init("controls.scroll"))) { _ in
            scroll.scrollTo("controls.actions", anchor: .bottom)
        }
        }""")
    entry = app / "SetEntry.swift"
    # List scroll targets must be direct rows. The baseline has an action
    # row, while the candidate groups the active set into a single card.
    anchor = ".listRowBackground(Color.clear)" if "WorkoutCard(" in entry.read_text(encoding="utf-8") else ".controlSize(.large)"
    replace(entry, anchor, anchor + '.id("controls.actions")')
    return dest


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 ios/VisualTests/prepare.py before|HEAD|<commit>")
    print(prepare(BASE if sys.argv[1] == "before" else sys.argv[1]))
