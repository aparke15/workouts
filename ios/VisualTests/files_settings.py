"""Prepare the file formats and settings overlay, or collect its captures.

    python3 -B ios/VisualTests/files_settings.py REF
    python3 -B ios/VisualTests/files_settings.py collect EXPORTED_ATTACHMENTS NEW_DIRECTORY
"""
import json
import re
import shutil
import sys
from pathlib import Path

from navigation import prepare_navigation
from prepare import HERE


def prepare_files(ref):
    dest = prepare_navigation(ref)
    tests = dest / "ios/WorkoutGuyUITests/FilesSettingsVisualTests.swift"
    source = (HERE / tests.name).read_text(encoding="utf8")
    available = (dest / "ios/WorkoutGuy/AccountView.swift").exists()
    if "#if FILES_SETTINGS" not in source:
        raise ValueError("Expected FILES_SETTINGS gates")
    tests.write_text(source.replace("#if FILES_SETTINGS", "#if true" if available else "#if false"), encoding="utf8")
    return dest


def collect(source, output):
    # collect.py keeps the established prefixes. This harness has its own.
    output.mkdir()
    for case in json.loads((source / "manifest.json").read_text()):
        for attachment in case["attachments"]:
            name = attachment["suggestedHumanReadableName"].split("_")[0].removesuffix(".png")
            if not re.fullmatch(r"files-[a-z-]+", name):
                continue
            original = source / attachment["exportedFileName"]
            original.resolve().relative_to(source.resolve())
            with original.open("rb") as image, (output / (name + ".png")).open("xb") as copy:
                shutil.copyfileobj(image, copy)
    if not any(output.glob("*.png")):
        raise SystemExit("No capture attachments found")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "collect":
        collect(Path(sys.argv[2]), Path(sys.argv[3]))
    elif len(sys.argv) == 2:
        print(prepare_files(sys.argv[1]))
    else:
        raise SystemExit(__doc__)
