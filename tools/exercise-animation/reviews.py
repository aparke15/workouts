"""Downsample linear-size 2x renders and assemble the review stills."""

import json
import sys
from pathlib import Path

from PIL import Image, ImageDraw

directory = Path(sys.argv[1])
metadata = json.loads((directory / "render.json").read_text(encoding="utf-8"))
name = metadata["name"]
frames = metadata["frames"]
prefix = {"bicep curl": "curl", "romanian deadlift": "rdl"}.get(name, name.replace(" ", "-"))
output = directory.parent if directory.name == prefix else directory

# Give the fixed-camera plank the same reference as the viewer's muscle
# view. Composite at twice the output size for a smooth circular edge.
inset = None
if name == "plank":
    size = (264, 264)
    with Image.open(directory / "raw-target.png") as target:
        inset = target.resize(size, Image.Resampling.LANCZOS)
    mask = Image.new("L", size)
    circle = (0, 0, size[0] - 1, size[1] - 1)
    ImageDraw.Draw(mask).ellipse(circle, fill=255)
    ImageDraw.Draw(inset).ellipse(circle, outline="#53535b", width=2)


def frame_path(number):
    return directory / f"{number:03}.png"


def downsample(source, target):
    with Image.open(directory / source) as raw:
        if inset and source != "raw-side.png":
            box = (640, 60, 904, 324)
            if raw.crop(box).convert("L").getextrema()[1] >= 25:
                raise ValueError(f"Muscle detail covers the exercise in {source}")
            raw.paste(inset, box, mask)
        image = raw.resize((480, 480), Image.Resampling.LANCZOS)
        if source != "raw-side.png":
            # Ignore the dark studio floor and contact shadows. Leave at
            # least 2% clear around moving plates, shoes and equipment.
            subject = image.convert("L").point([0] * 25 + [255] * 231)
            if name == "lat pulldown":
                # Only a thin vertical cable should exit the top of the shot.
                cable = subject.crop((0, 0, 480, 16)).getbbox()
                if not cable or cable[0] < 220 or cable[2] > 260 or cable[2] - cable[0] > 4 or cable[1] != 0:
                    raise ValueError(f"Check overhead cable for {source}: {cable}")
                subject.paste(0, (0, 0, 480, 16))
            bounds = subject.getbbox()
            if not bounds or min(bounds[0], bounds[1], 480 - bounds[2], 480 - bounds[3]) < 10:
                raise ValueError(f"Check framing for {name} {source}: {bounds}")
        image.save(target)


def strip(name, paths):
    sheet = Image.new("RGB", (480 * len(paths), 480))
    for index, path in enumerate(paths):
        with Image.open(path) as frame:
            sheet.paste(frame, (480 * index, 0))
    sheet.save(output / name)


for number in range(1, frames + 1):
    downsample(f"raw-{number:03}.png", frame_path(number))
downsample("raw-side.png", output / f"{prefix}-side.png")
strip(f"{prefix}-sheet.png", [frame_path(1 + round(frames * i / 8)) for i in range(5)])
if prefix == "curl":
    downsample("raw-037.png", output / "curl-peak.png")
reference = output.parent / (
    "map/frames/romanian-deadlift/037.png" if prefix == "rdl" else "v3/019.png"
)
if prefix in ("rdl", "curl") and reference.exists():
    strip(f"{prefix}-compare.png", [reference, frame_path(37 if prefix == "rdl" else 19)])
