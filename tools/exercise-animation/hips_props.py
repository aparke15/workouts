"""A shared foam roller, a 45-degree extension bench and a calf block."""

import math

from mathutils import Vector

from equipment import _materials, block, rod
from figure import surface
from pose import rotation, transform

# Local coordinates on the extension bench run from the soles up the legs.
INCLINE = rotation("X", 45)
PLATFORM = Vector((0, 0.365, 0.295))
ROLLER = Vector((0, 0.092, 0.18))
FOAM_RADIUS = 0.05
# Circular crown of the calf block, in the sagittal plane.
CROWN = 0.085
AXLE = 0.065


def foam_roller():
    rubber, _ = _materials()
    return [rod("Foam", (-0.215, 0, 0), (0.215, 0, 0), FOAM_RADIUS, rubber, 12, None)]


def extension_bench():
    rubber, steel = _materials()

    def inclined(name, size, center, material):
        part = block(name, size, center, material, None)
        part.matrix_world = transform(INCLINE, PLATFORM + INCLINE @ Vector(center))
        return part

    return [
        block("Base", (0.065, 1.04, 0.05), (0, 0, 0.025), steel, None),
        *[block("Foot", (0.56, 0.06, 0.05), (0, y, 0.025), rubber, None) for y in (-0.55, 0.55)],
        inclined("Footplate", (0.48, 0.34, 0.03), (0, -0.06, -0.015), steel),
        inclined("Heel post", (0.04, 0.04, 0.19), (0, ROLLER.y, 0.09), steel),
        inclined("Thigh pad", (0.42, 0.05, 0.205), (0, -0.138, 0.68), rubber),
        inclined("Rail", (0.055, 0.06, 0.92), (0, -0.193, 0.28), steel),
        # Support the rail farther down the incline, clear of the crossed
        # forearms as they swing under the pad at the bottom of the hinge.
        block("Strut", (0.05, 0.05, 0.465), (0, -0.115, 0.273), steel, None),
    ]


def calf_block():
    """A broad raised step with a radiused top so a rigid sole can roll."""
    rubber, _ = _materials()
    profile = [(-CROWN, 0), (CROWN, 0)]
    for angle in range(90, -91, -15):
        a = math.radians(angle)
        profile.append((CROWN * math.sin(a), AXLE + CROWN * math.cos(a)))
    n = len(profile)
    vertices = [(x, y, z) for x in (-0.265, 0.265) for y, z in profile]
    faces = [(i, (i + 1) % n, (i + 1) % n + n, i + n) for i in range(n)]
    faces.extend([tuple(reversed(range(n))), tuple(range(n, 2 * n))])
    step = surface("Step", vertices, faces, rubber)
    for face in step.data.polygons:
        face.use_smooth = False
    return [step]


PROPS = {"foam-roller": foam_roller, "extension-bench": extension_bench, "calf-block": calf_block}
