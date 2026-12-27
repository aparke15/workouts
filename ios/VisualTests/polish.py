"""Final UI polish captures (#123): prepare a disposable export, collect, or compare appearances.

python3 -B ios/VisualTests/polish.py prepare HEAD
python3 -B ios/VisualTests/polish.py collect EXPORTED_ATTACHMENTS NEW_DIRECTORY --appearance light
python3 -B ios/VisualTests/polish.py appearances LIGHT_DIRECTORY DARK_DIRECTORY

There are no approved references for these captures yet. A person reviews the
first set. Nothing here writes into a references folder.
"""
import argparse
import json
import re
import shutil
import sys
from pathlib import Path

import theme
from prepare import HERE, replace

THEMES = ("midnight", "system", "wheat", "floor", "gray", "hues", "red")
STATES = ("home", "progress", "account", "themes", "backups")
SIZES = ("default", "large")


def names(appearance):
    return [f"polish-{appearance}-{t}-{state}-{size}.png" for size in SIZES for t in THEMES for state in STATES]


def prepare_polish(ref):
    # The theme overlay turns animations off and seeds the settings row.
    dest = theme.prepare_theme(ref)
    shutil.copyfile(HERE / "PolishVisualTests.swift", dest / "ios/WorkoutGuyUITests/PolishVisualTests.swift")
    # Boundary palettes arrive from the test, one per launch.
    replace(dest / "ios/WorkoutGuy/TrainingModel.swift", 'let colors = fixture == "custom" ? ',
            'let colors = fixture == "custom" ? ProcessInfo.processInfo.environment["THEME_CUSTOM"]'
            '.map { ",\\"customTheme\\":" + $0 } ?? ')
    return dest


def collect(source, output, appearance):
    output.mkdir()
    for case in json.loads((source / "manifest.json").read_text()):
        for attachment in case["attachments"]:
            name = attachment["suggestedHumanReadableName"].split("_")[0].removesuffix(".png")
            if not re.fullmatch(rf"polish-{appearance}-[a-z]+-[a-z]+-(default|large)", name):
                continue
            original = source / attachment["exportedFileName"]
            original.resolve().relative_to(source.resolve())
            with original.open("rb") as image, (output / (name + ".png")).open("xb") as copy:
                shutil.copyfileobj(image, copy)
    found = sorted(p.name for p in output.glob("*.png"))
    if found != sorted(names(appearance)):
        raise SystemExit(f"Expected {len(names(appearance))} polish captures, found {len(found)}: {found}")


def appearances(light, dark):
    """A chosen theme must not follow the phone's appearance. Only System may differ."""
    changed, same = [], []
    for name in names("light"):
        other = name.replace("polish-light-", "polish-dark-", 1)
        equal = (light / name).read_bytes() == (dark / other).read_bytes()
        if name.startswith("polish-light-system-"):
            if equal:
                same.append(name)
        elif not equal:
            changed.append(name)
    if changed or same:
        raise SystemExit(f"Followed the phone's appearance: {changed}. System did not follow it: {same}")
    print(f"{len(names('light'))} captures: chosen themes ignore the phone's appearance and System follows it")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("prepare").add_argument("ref")
    c = sub.add_parser("collect")
    c.add_argument("source", type=Path)
    c.add_argument("output", type=Path)
    c.add_argument("--appearance", choices=("light", "dark"), required=True)
    a = sub.add_parser("appearances")
    a.add_argument("light", type=Path)
    a.add_argument("dark", type=Path)
    args = parser.parse_args()
    if args.command == "prepare":
        print(prepare_polish(args.ref))
    elif args.command == "collect":
        collect(args.source, args.output, args.appearance)
    else:
        appearances(args.light, args.dark)


if __name__ == "__main__":
    sys.exit(main())
