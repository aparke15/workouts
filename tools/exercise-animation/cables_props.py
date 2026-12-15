"""Low-poly hardware. Pulley, bar and rope-grip origins are the cable sockets."""

from mathutils import Vector

from equipment import _materials, block, rod
from pose import rotation, transform

# Offsets of rail and braced feet from the low pulley in the row station.
RAIL = -0.1
POST = -0.395  # side-mounted so the rail leaves the front view clear
LOW = 0.705
ANKLE = Vector((0.17, 0.256, 0.316))
SOLE = rotation("X", -69)
SOCKET = 0.056  # distance from grip centre to rope exit


def station():
    rubber, metal = _materials()
    return [block("Column", (0.058, 0.072, 2), (POST, RAIL, 1), rubber, None),
            block("Foot", (0.66, 0.23, 0.04), (POST / 2, RAIL, 0.02), metal, None)]


def pulley():
    rubber, metal = _materials()
    return [block("Arm", (-POST, 0.056, 0.046), (POST / 2, RAIL, -0.023), metal, None),
            block("Carriage", (0.092, 0.118, 0.113), (0, -0.074, 0), rubber, None),
            rod("Axle", (-0.058, -0.05, 0), (0.058, -0.05, 0), 0.022, metal, 8, None),
            block("Guide", (0.043, 0.036, 0.045), (0, -0.012, 0), metal, None)]


def platform():
    rubber, metal = _materials()
    parts = [block("Base", (0.74, 0.46, 0.038), (-0.095, 0.08, 0.019), rubber, None),
             block("Column", (0.058, 0.072, LOW), (POST, RAIL, LOW / 2), metal, None),
             block("Support", (0.075, 0.29, 0.32), (0, 0.006, 0.16), metal, None)]
    # Top of the plate coincides with the sole plane 90 mm below the ankle.
    plate = ANKLE + SOLE @ Vector((0, -0.056, -0.11))
    pad = block("Footplate", (0.53, 0.37, 0.04), (0, 0, 0), rubber, None)
    pad.matrix_world = transform(SOLE, (0, plate.y, plate.z))
    return [*parts, pad]


def bar():
    rubber, metal = _materials()
    parts = [rod("Shaft", (-0.293, 0, 0), (0.293, 0, 0), 0.013, metal, 8, None),
             rod("Swivel", (-0.023, 0, 0), (0.023, 0, 0), 0.026, rubber, 8, None)]
    for side in (-1, 1):
        parts.append(rod("Grip", (side * 0.135, 0, 0), (side * 0.285, 0, 0),
                         0.017, rubber, 8, None))
    return parts


def rope_grip():
    rubber, metal = _materials()
    return [rod("Handle", (0, 0, 0), (0, 0, 0.13), 0.016, rubber, 8, None),
            rod("Stop", (0, 0, 0.108), (0, 0, 0.143), 0.035, rubber, 8, None),
            rod("Cap", (0, 0, 0.143), (0, 0, 0.148), 0.023, metal, 8, None)]


PROPS = {"cable-station": station, "cable-pulley": pulley, "row-platform": platform,
         "cable-bar": bar, "rope-grip": rope_grip}
