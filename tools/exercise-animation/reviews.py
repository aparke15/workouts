"""Downsample linear-size 2x renders and assemble the review stills."""

import sys
from pathlib import Path

from PIL import Image

from exercises.bicep_curl import FRAMES

directory = Path(sys.argv[1])
rdl = "--rdl" in sys.argv
prefix = "rdl" if rdl else "curl"
output = directory.parent if directory.name == prefix else directory


def frame_path(number):
    return directory / f"{number:03}.png"


def downsample(source, target):
    with Image.open(directory / source) as raw:
        raw.resize((480, 480), Image.Resampling.LANCZOS).save(target)


def strip(name, paths):
    sheet = Image.new("RGB", (480 * len(paths), 480))
    for index, path in enumerate(paths):
        with Image.open(path) as frame:
            sheet.paste(frame, (480 * index, 0))
    sheet.save(output / name)


for number in range(1, FRAMES + 1):
    downsample(f"raw-{number:03}.png", frame_path(number))
downsample("raw-side.png", output / f"{prefix}-side.png")
strip(f"{prefix}-sheet.png", [frame_path(number) for number in (1, 10, 19, 28, 37)])
if not rdl:
    downsample("raw-037.png", output / "curl-peak.png")
reference = output.parent / (
    "map/frames/romanian-deadlift/037.png" if rdl else "v3/019.png"
)
if reference.exists():
    strip(f"{prefix}-compare.png", [reference, frame_path(37 if rdl else 19)])
