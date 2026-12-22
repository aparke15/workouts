"""Seal rows, inclined chest pads and independent levers."""

from mathutils import Vector
from pose import Pose, lerp
from pulls import grasp
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, sit, stroke
from .rows import retract, row_arm, row_bar


def incline(rig, t, *, pitch=55, tool="pair", single=False):
    d = stroke(t)
    flat = pitch == 90
    height = 1.067 if flat else 0.722 if tool == "bell" else 0.692
    width = 0.273 if flat else 0.296
    p = Pose(rig)
    turn = rx(pitch)
    p.turn(turn)
    hips = Vector((0, 0, height))
    p.hips(hips)
    p.bend("head", rx(-12))
    f = Frame(p)
    sides = (1,) if single else SIDES
    retract(p, d, sides)
    for s in SIDES:
        if flat:
            p.delta[f"thigh{s}"] = turn
            p.delta[f"shin{s}"] = turn
            p.delta[f"foot{s}"] = rx(116) @ rz(-s * 7)
        else:
            p.leg(s, (s * 0.383, 0.413, 0.09), (s * 0.514, -1, 0), rz(s * 14))
    # The pad's upper face meets the sternum. Leave its underside clear
    # for a continuous path all the way from the hang to the top of the row.
    length = 1.396 if flat else 0.684
    middle = hips + turn @ Vector((0, -0.177, 0.56 - length / 2))
    f.box(middle, (width, 0.07, length), turn=turn)
    if flat:
        for y in (-0.524, 0.694):
            f.post((0, y, 0), height - 0.211)
            f.box((0, y, 0.031), (0.622, 0.107, 0.062), "steel")
    else:
        base = middle + turn @ Vector((0, -0.055, -0.21))
        f.box((0, 0.079, 0.034), (0.088, 0.875, 0.068), "frame")
        for y in (-0.314, 0.474):
            f.box((0, y, 0.029), (0.654, 0.099, 0.058), "steel")
        f.tube((0, 0.166, 0.046), base, 0.044)
        f.tube((0, -0.251, 0.045), base + turn @ Z * 0.188, 0.032)
        f.box(middle + turn @ Vector((0, -0.06, -0.116)), (0.083, 0.052, 0.444), "steel", turn)
    if tool in ("bar", "smith"):
        stop = hips + turn @ Vector((0, -0.231, 0.348 if flat else 0.403))
        row_bar(f, d, stop, stop.y, 0.333, guided=tool == "smith")
    else:
        for s in sides:
            row_arm(f, s, d, bell=tool == "bell", steep=pitch - 46)
        if single:
            grip = Vector((-0.208, -0.245, height - 0.097))
            grasp(p, -1, grip, rz(90), (-0.55, 0.96, -0.23))
            f.tube(grip - Y * 0.12, grip + Y * 0.106, 0.019, "rubber")
            f.tube(grip + Y * 0.098, base, 0.022)
    return f


def machine(rig, t):
    d = stroke(t)
    f = sit(rig, lean=5, height=0.561, foot=0.488, bench=False)
    p = f.pose
    retract(p, d)
    f.box((0, -0.068, 0.405), (0.345, 0.373, 0.07))
    f.post((0, 0.036, 0.046), 0.34, 0.087)
    f.box((0, -0.427, 0.036), (0.106, 1.104, 0.072), "frame")
    f.box((0, -0.207, 0.967), (0.239, 0.067, 0.309), turn=rx(5))
    f.tube((0, -0.814, 0.746), (0, -0.218, 0.957), 0.036)
    f.rail(0, -0.864, 1.584)
    f.box((0, -0.864, 0.261 + d * 0.329), (0.345, 0.146, 0.291), "rubber")
    f.box((0, -0.652, 1.545), (0.077, 0.512, 0.078), "frame")
    f.tube((-0.428, -0.43, 1.545), (0.428, -0.43, 1.545), 0.035)
    f.box((0, -0.851, 0.029), (0.713, 0.096, 0.058), "frame")
    for s in SIDES:
        pivot = Vector((0.391 * s, -0.43, 1.545))
        handle = pivot + rx(lerp(-27.2, 27, d)) @ -Z * 0.63
        grip = handle - s * X * 0.108
        f.disc(pivot, 0.062, 0.098)
        f.tube(pivot, handle, 0.027)
        f.tube(handle, grip, 0.017)
        f.tube(grip - Z * 0.108, grip + Z * 0.108, 0.022, "rubber")
        hand = rx(-90 + 13 * d) @ rz(-s * 90)
        grasp(p, s, grip, hand, (s * 0.41, 1, -0.81))
    return f


add("bench pull", incline, pitch=90, tool="bar", az=122, el=33)
add("chest-supported smith machine row", incline, tool="smith", az=134, el=29)
add("chest-supported dumbbell row", incline, az=136, el=25)
add("single-arm chest-supported dumbbell row", incline, single=True, side=1, az=128, el=25)
add("chest-supported kettlebell row", incline, tool="bell", az=142, el=25)
add("dumbbell bench pull", incline, pitch=64, az=122, el=30)
add("chest-supported machine row", machine, az=132, el=20)
