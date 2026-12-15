"""Original, low-poly station parts. All dimensions in metres, facing -Y."""

from mathutils import Matrix, Vector

from equipment import _materials, block, rod
from figure import surface
from pose import rotation

LEAN = 12
HANDLE = Vector((0.285, -0.025, -0.065))
GRIP_ANGLE = -24
SEATED = 0.65  # hip height
LEVER = 0.354  # knee axis to roller centre
PAD = 0.083  # knee centre to the middle of the inner or outer pad
PRESS = 0.36
RAIL = 0.37
CANT = 22  # plate tilt relative to the normal to the 45 degree guides
STANCE = 0.214
GUIDE = rotation("X", -135)
AXLE = Vector((0, 0.115, -0.138))  # in the sled's frame


def box(label, size, center, material, tilt=0):
    part = block(label, size, center, material, bevel=0)
    if tilt:
        part.matrix_world = Matrix.Translation(center) @ rotation("X", tilt).to_4x4()
    return part


def seat_pad():
    """A sliding cushion. The front lip slopes down away from the calves."""
    rubber, _ = _materials()
    profile = [(0.118, -0.186), (0.118, -0.137), (-0.062, -0.137),
               (-0.304, -0.082), (-0.304, -0.118), (-0.265, -0.186)]
    n = len(profile)
    points = [(x, y, z) for x in (-0.215, 0.215) for y, z in profile]
    faces = [tuple(reversed(range(n))), tuple(range(n, 2 * n))]
    for i in range(n):
        j = (i + 1) % n
        faces.append((i, j, j + n, i + n))
    pad = surface("Seat", points, faces, rubber)
    for face in pad.data.polygons:
        face.use_smooth = False
    return [pad]


def seat():
    """Origin at hip midpoint. The press reclines this whole assembly."""
    rubber, steel = _materials()
    lean = rotation("X", -LEAN)
    parts = [
        box("Back", (0.305, 0.07, 0.827), lean @ Vector((0, 0.164, 0.285)), rubber, -LEAN),
        box("Headrest", (0.218, 0.097, 0.164), lean @ Vector((0, 0.14, 0.78)), rubber, -LEAN),
        box("Crossmember", (0.606, 0.077, 0.047), (0, 0.023, -0.198), steel),
    ]
    for side in (-1, 1):
        x = side * HANDLE.x
        parts.extend([
            box("Riser", (0.032, 0.032, 0.106), (x, 0.038, -0.139), steel),
            box("Grip", (0.032, 0.179, 0.032), (x, HANDLE.y, HANDLE.z), rubber, GRIP_ANGLE),
        ])
    return parts


def pedestal():
    _, steel = _materials()
    return [
        box("Foot", (0.56, 0.48, 0.039), (0, -0.035, 0.0195), steel),
        box("Column", (0.09, 0.105, 0.403), (0, 0.038, 0.2365), steel),
        box("Hub plate", (0.218, 0.092, 0.035), (0, 0, 0.136), steel),
    ]


def knee_arm():
    """One pivot, lever and transverse roller for both knee motions and the lap restraint."""
    rubber, steel = _materials()
    roller = rod("Roller", (-0.21, 0, -LEVER), (0.215, 0, -LEVER), 0.051, rubber, 12, None)
    for face in roller.data.polygons:
        face.use_smooth = len(face.vertices) == 4
    return [
        roller,
        box("Arm", (0.032, 0.039, LEVER), (-0.23, 0, -LEVER / 2), steel),
        box("Axle", (0.047, 0.04, 0.04), (-0.23, 0, -LEVER), steel),
        rod("Pivot", (-0.29, 0, 0), (-0.196, 0, 0), 0.04, rubber, 8, None),
    ]


def link():
    """A knee pivot support or a swing arm under a hip machine footrest."""
    _, steel = _materials()
    return [box("Link", (0.04, 0.48, 0.04), (0, 0, 0), steel)]


def hip_pad():
    """Half a turn about Z exchanges inner and outer contact, preserving sole height."""
    rubber, steel = _materials()
    return [
        block("Thigh pad", (0.05, 0.137, 0.163), (PAD, 0, 0.003), rubber, 0.011),
        box("Link", (0.025, 0.041, 0.49), (PAD + 0.009, 0, -0.288), steel),
        box("Platform", (0.175, 0.31, 0.024), (0, 0, -0.519), rubber),
    ]


def press_frame():
    """One of two rail assemblies. A rail runs under each end of the sled axle."""
    _, steel = _materials()
    # Project the runner centre onto the normal to the rails.
    offset = (rotation("X", CANT) @ AXLE).y
    center = Vector((0, 0, PRESS)) + GUIDE @ Vector((0, offset, -0.58))
    return [
        box("Base", (0.057, 1.65, 0.05), (0, -0.202, 0.025), steel),
        box("Upright", (0.044, 0.049, 1.044), (0, -0.949, 0.567), steel),
        box("Guide", (0.033, 1.352, 0.035), center, steel, -45),
        box("Rear support", (0.044, 0.049, 0.16), (0, -0.083, 0.12), steel),
        box("Seat mount", (0.166, 0.055, 0.055), (0, -0.085, 0.179), steel),
    ]


def sled():
    """Split tread plates on one carriage. Origin between the ankles."""
    rubber, steel = _materials()
    parts = [box("Axle", (0.748, 0.052, 0.05), AXLE, steel)]
    for side in (-1, 1):
        parts.extend([
            box("Tread", (0.166, 0.358, 0.039), (side * STANCE, -0.045, -0.1095), rubber),
            box("Rib", (0.039, 0.313, 0.025), (side * STANCE, -0.058, -0.14), steel),
            box("Runner", (0.079, 0.08, 0.16), AXLE + Vector((side * RAIL, 0, 0)), rubber, -CANT),
        ])
    return parts


PROPS = {
    "leg-seat": seat, "seat-pad": seat_pad, "leg-base": pedestal,
    "knee-arm": knee_arm, "leg-link": link, "hip-pad": hip_pad,
    "press-frame": press_frame, "press-sled": sled,
}
