"""Decode registered clips and verify framing, timing and highlighted targets."""
import json
import subprocess
import sys
import zlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
MEDIA = ROOT / "public/exercise-media"
DATA = ROOT / "src/data/howtos"
CLIPS = json.loads((DATA / "animations.json").read_text("utf-8"))["clips"]
DEMOS = json.loads((DATA / "rig.json").read_text("utf-8"))["demos"]


def verify(name):
    clip = CLIPS[name]
    path = MEDIA / clip["file"]
    track = json.loads(zlib.decompress((MEDIA / DEMOS[name]["track"]).read_bytes()))
    streams = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-of", "json", "-show_entries",
        "stream=codec_type,codec_name,pix_fmt,width,height,avg_frame_rate", path,
    ]))["streams"]
    expected = dict(codec_type="video", codec_name="h264", pix_fmt="yuv420p",
                    width=480, height=480, avg_frame_rate="20/1")
    assert len(streams) == 1 and expected.items() <= streams[0].items(), (name, streams)
    assert clip.get("loop", True) == track.get("loop", True), name
    raw = subprocess.check_output([
        "ffmpeg", "-loglevel", "error", "-xerror", "-nostdin", "-threads", "2", "-i", path,
        "-pix_fmt", "rgb24", "-f", "rawvideo", "-",
    ])
    frames = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 480, 480, 3)
    assert len(frames) * 50 == clip["durationMs"] == track["durationMs"], name
    red, green, blue = frames.transpose(3, 0, 1, 2)
    active = ((green > 85) & (green.astype(np.int16) - np.maximum(red, blue) > 25)).sum(axis=(1, 2))
    mask = green > 39  # avoid H.264 ringing around edges
    if name == "lat pulldown":
        # Only the narrow extension of the pulley cable leaves the top of the studio.
        wire = np.where(mask[:, :16].any((0, 1)))[0]
        assert wire.min() > 220 and wire.max() < 260 and len(wire) < 6, name
        mask[:, :16] = False
    y, x = np.nonzero(mask.any(axis=0))
    border = min(x.min(), 479 - x.max(), y.min(), 479 - y.max())
    problems = []
    if border < 10:
        problems.append("cropped")
    if mask.sum(axis=(1, 2)).min() < 500:
        problems.append("blank frame")
    if track["muscles"] and (active.max() < 75 or active.min() < 20):
        problems.append("hidden target")
    if not track["muscles"] and active.max() > 20:
        problems.append("unexpected target")
    if np.array_equal(frames, np.broadcast_to(frames[0], frames.shape)):
        problems.append("static video")
    print(name, len(frames), "frames, margin", border, "px, active", active.min(), "to", active.max(),
          ", ".join(problems), flush=True)
    return name, len(frames), int(border), problems


if __name__ == "__main__":
    if len(sys.argv) == 1 and CLIPS.keys() != DEMOS.keys():
        sys.exit(f"Track/video mismatch: {sorted(CLIPS.keys() ^ DEMOS.keys())}")
    with ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(verify, sys.argv[1:] or CLIPS))
    print(len(results), "clips,", sum(row[1] for row in results), "frames, minimum margin",
          min(row[2] for row in results), "px")
    failures = {row[0]: row[-1] for row in results if row[-1]}
    if failures:
        sys.exit(str(failures))
