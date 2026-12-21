"""Copy named screenshots from one exported XCTest attachment manifest."""
import json
from pathlib import Path
import re
import shutil
import sys


def collect(source, output):
    output.mkdir()
    for case in json.loads((source / "manifest.json").read_text()):
        for attachment in case["attachments"]:
            name = attachment["suggestedHumanReadableName"].split("_")[0].removesuffix(".png")
            if not re.fullmatch(r"(navigation|controls|guide|weekly|body|program|exercise|correction)-[a-z-]+", name):
                continue
            original = source / attachment["exportedFileName"]
            original.resolve().relative_to(source.resolve())
            with original.open("rb") as image, (output / (name + ".png")).open("xb") as copy:
                shutil.copyfileobj(image, copy)
    if not any(output.glob("*.png")):
        raise SystemExit("No capture attachments found")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("Usage: collect.py EXPORTED_ATTACHMENTS NEW_DIRECTORY")
    collect(Path(sys.argv[1]), Path(sys.argv[2]))
