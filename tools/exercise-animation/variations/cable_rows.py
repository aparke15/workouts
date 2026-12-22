"""Low and chest-height cables, footplates, kneeling supports and bands."""

import math
from mathutils import Vector

from cables_props import ANKLE, LOW, POST, SOLE
from pose import Pose, lerp
from pulls import grasp, reach
from . import add
from .common import Frame, SIDES, X, Y, Z, arm, hinge, pulley, rx, ry, rz, straight_wrist, stroke
from .rows import retract
from .tabletop import kneel


def d_handle(f, s, source, distance=0.116):
    """Swivel the stirrup about its actual grip axis as the hand turns."""
    grip = f.grip(s)
    axis = f.pose.delta[f"hand{s}"] @ X
    line = source - grip
    radial = (line - axis * axis.dot(line)).normalized()
    nose = grip + radial * distance
    f.tube(grip - axis * 0.073, grip + axis * 0.073, 0.017, "rubber")
    for sign in SIDES:
        f.tube(grip + sign * axis * 0.074, nose, 0.011, "steel")
    f.tube(nose, source, 0.006, "chrome")


def bar(f, source, width):
    center = (f.grip(1) + f.grip(-1)) / 2
    f.tube(source, center, 0.006, "chrome")
    f.tube(center - X * (width + 0.132), center + X * (width + 0.132), 0.014, "chrome")
    for s in SIDES:
        grip = f.grip(s)
        f.tube(grip - X * 0.094, grip + X * 0.094, 0.018, "rubber")


def brace(p):
    """Rest a free hand on the top of the thigh."""
    joint = p.head("thigh-1")
    knee = p.head("shin-1")
    target = joint.lerp(knee, 0.658) + Z * 0.117
    straight_wrist(p, -1, target, (-0.597, 1, -0.3), X)


def pull(rig, t, *, mode):
    a = stroke(t)
    single = mode in ("single", "kneel")
    standing = mode == "band"
    wide = mode == "wide"
    if standing:
        p = hinge(rig, 1, hips=(0, 0.061, 0.893))
        f = Frame(p)
        source = Vector((0, -1.397, 1.319))
        f.rail(0, source.y, 1.625)
        f.disc(source, 0.047, 0.112, "band")
    elif mode == "kneel":
        p = Pose(rig)
        p.hips((0, 0, 0.473))
        for s in SIDES:
            kneel(p, s)
        f = Frame(p)
        source = pulley(f, (0.237, -1.349, 0.949), 1.46)
    else:
        p = Pose(rig)
        p.hips((0, 0, 0.583))
        station = -1.03
        for s in SIDES:
            p.leg(s, (s * ANKLE.x, station + ANKLE.y, ANKLE.z), (s * 0.14, 0, 1), SOLE)
        f = Frame(p)
        f.item("row-platform", (0, station, 0))
        f.bench((0, 0.28, 0))
        source = Vector((0, station, LOW))
        f.tube((POST, station - 0.1, LOW), source, 0.027)
        f.disc(source, 0.051, 0.092)
    p.bend("spine", rx(3 - 5 * a))
    sides = (1,) if single else SIDES
    retract(p, a, sides)
    width = 0.411 if wide else 0.264
    for s in sides:
        shoulder = p.head(f"arm{s}")
        hand = rx(-96 + 14 * a) @ rz(180 if wide else -s * 90)
        offset = hand @ (p.grip(s) - p.rest(f"hand{s}"))
        z = shoulder.z + lerp(-0.143 if wide or standing else -0.078, -0.161 if wide else -0.218, a)
        span = (s * width - offset.x - shoulder.x) ** 2 + (z - offset.z - shoulder.z) ** 2
        far = shoulder.y - math.sqrt(reach(p) ** 2 - span) + offset.y
        grip = Vector((s * width, lerp(far, shoulder.y - (0.175 if wide else 0.105), a), z))
        grasp(p, s, grip, hand, (s * (1.21 if wide else 0.377), 0.739, -0.93))
        if standing:
            f.tube(source + s * 0.044 * X, f.handle(s), 0.011, "band")
    if wide:
        bar(f, source, width)
    if single:
        if mode == "kneel":
            arm(p, -1, ry(11), rx(-13) @ ry(7))
        else:
            brace(p)
        d_handle(f, 1, source)
    return f


def low(rig, t):
    p = hinge(rig, 52, hips=(0, 0.261, 0.812))
    a = stroke(t)
    p.bend("head", rx(-12))
    retract(p, a)
    f = Frame(p)
    source = pulley(f, (0, -1.436, 0.137), 1.43)
    center = p.point("spine", (0, -0.177, 1.246))
    start = Vector((0, -0.674, 0.665))
    for s in SIDES:
        hand = rx(-47 - 12 * math.sin(a * math.pi)) @ rz(180)
        grip = start.lerp(center, a) + s * 0.299 * X
        grasp(p, s, grip, hand, (s * 0.395, 1, 0.18))
    bar(f, source, 0.299)
    return f


add("banded standing row", pull, mode="band", az=125, el=17)
add("kneeling cable row", pull, mode="kneel", side=1, az=129, el=21)
add("one-arm seated cable row", pull, mode="single", side=1, az=127, el=21)
add("wide grip seated cable row", pull, mode="wide", az=139, el=24)
add("cable bent-over row", low, az=121, el=23)
