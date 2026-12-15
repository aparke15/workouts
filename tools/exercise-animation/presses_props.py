"""Stations for the pressing demos: an adjustable bench in two parts and half a dip station.

The tracks place the parts, so the incline and upright set-ups share one frame
and one backrest, and one side of the dip station serves both. Only the pads
are chamfered: that costs about 270 B gzip a block against 100 B plain.
"""

import math

from mathutils import Matrix, Vector

from equipment import _materials, block, rod
from figure import surface
from pose import rotation, transform

SEAT = 0.45  # seat height
BACK = 0.137  # rib cage depth behind the bone line, as on the flat bench
THICK = 0.07
DIP_BAR = 0.305  # half the distance between the bars, just outside the shoulders
DIP_HEIGHT = 1.0

# Trunk angle above horizontal, hip joint height and where the pad starts
# along the trunk, measured from the hips.
INCLINE = (30, 0.6, 0)
UPRIGHT = (80, 0.597, -0.06)


def adjustable_bench():
    """Seat and frame. Origin on the floor below the hip joints, head toward +Y."""
    rubber, steel = _materials()
    return [block("Seat", (0.28, 0.36, THICK), (0, -0.12, SEAT - THICK / 2), rubber, 0.014),
            block("Rail", (0.06, 0.9, 0.05), (0, 0.23, 0.06), steel, 0),
            block("Post", (0.06, 0.06, 0.3), (0, -0.16, 0.23), steel, 0),
            block("Column", (0.05, 0.05, 0.41), (0, 0.25, 0.28), steel, 0),
            block("Front foot", (0.4, 0.06, 0.035), (0, -0.2, 0.0175), steel, 0),
            block("Rear foot", (0.4, 0.06, 0.035), (0, 0.65, 0.0175), steel, 0)]


def backrest():
    """Pad along +Y with its face up, and the adjustment plate below it. Origin at the foot of the face."""
    rubber, steel = _materials()
    outline = [(0, -THICK)] + [(0.2 * math.cos(a), -THICK - 0.2 * math.sin(a))
                               for a in (math.radians(25 * k) for k in range(5))]
    n = len(outline)
    vertices = [(x, y, z) for x in (-0.012, 0.012) for y, z in outline]
    faces = [tuple(range(n)), tuple(reversed(range(n, 2 * n)))]
    faces += [(k, k + n, (k + 1) % n + n, (k + 1) % n) for k in range(n)]
    plate = surface("Plate", vertices, faces, steel)
    for face in plate.data.polygons:
        face.use_smooth = False
    return [block("Backrest", (0.28, 0.94, THICK), (0, 0.47, -THICK / 2), rubber, 0.014), plate]


def bench_at(setting):
    """Scene attachments for the adjustable bench, the pad touching a trunk in this setting."""
    angle, hip, low = setting
    turn = rotation("X", angle)
    foot = Vector((0, 0, hip)) + turn @ Vector((0, low, -BACK))
    return [("adjustable-bench", None, Matrix.Identity(4)), ("backrest", None, transform(turn, foot))]


def dip_bar():
    """Left side of a dip station, bar along Y. Origin on the floor midway between the two grips."""
    _, steel = _materials()
    x = DIP_BAR
    upright = DIP_HEIGHT - 0.02
    return [rod("Bar", (x, -0.34, DIP_HEIGHT), (x, 0.34, DIP_HEIGHT), 0.019, steel, 10, 0),
            block("Foot", (0.05, 0.9, 0.04), (x, 0, 0.02), steel, 0),
            block("Front", (0.04, 0.04, upright), (x, -0.28, upright / 2), steel, 0),
            block("Rear", (0.04, 0.04, upright), (x, 0.28, upright / 2), steel, 0),
            # Each side brings one full-width brace, so the pair has one at either end.
            block("Brace", (x * 2, 0.04, 0.03), (0, -0.35, 0.015), steel, 0)]


def dip_station():
    return [("dip-bar", None, Matrix.Identity(4)), ("dip-bar", None, rotation("Z", 180).to_4x4())]


PROPS = {"adjustable-bench": adjustable_bench, "backrest": backrest, "dip-bar": dip_bar}
