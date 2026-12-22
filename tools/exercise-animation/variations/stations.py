"""Footplates, leg curl levers, and knee and hip pivots on padded stations."""
import math

from mathutils import Vector
from exercises.glute_hyperextension import extension
from exercises.leg_press import SHOE
from leg_machines import knee_pose, sit
from leg_machines_props import AXLE, GUIDE, PRESS, RAIL
from pose import Pose, lerp, rep
from squats_pose import trunk_lean

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, rz, straight_wrist, stroke


def leg_press(rig, t, *, width=0.191, high=False, one=False, horizontal=False):
    p, hardware = sit(rig, 0.622 if horizontal else PRESS, recline=0 if horizontal else 38)
    f = Frame(p, hardware)
    depth = 1 - stroke(t) if horizontal else rep(t, 0.042, 0.469, 0.545, 0.944)
    femur = p.length("thigh1", "shin1")
    tibia = p.length("shin1", "foot1")
    bend = math.radians(lerp(14, 94 if horizontal else 99, depth))
    reach = femur ** 2 + tibia ** 2 + 2 * femur * tibia * math.cos(bend) - (width - 0.085) ** 2
    shoe = rx(-76) if horizontal else SHOE
    axis = -Y if horizontal else GUIDE @ -Z
    offset = -0.111 if high else 0.084 if width < 0.13 else 0
    shift = shoe @ (Y * offset)
    along = axis.dot(shift)
    travel = math.sqrt(reach + along ** 2 - shift.length_squared) - along
    center = Vector((0, 0, 0.622 if horizontal else PRESS)) + axis * travel
    tread = center + shoe @ Vector((0, -0.049, -0.111))
    f.box(tread, (0.723, 0.554, 0.042), "rubber", shoe)
    axle = center + shoe @ AXLE
    f.tube(axle - X * RAIL, axle + X * RAIL, 0.027, "steel")
    for s in SIDES:
        if one and s == -1:
            p.leg(s, (s * 0.146, -0.387, 0.09), (-0.166, -1, 1), rz(-4))
        else:
            yaw = -6 if width < 0.13 else 11 if width > 0.242 else 3
            ankle = center + X * (s * width) + shift
            pole = Vector((s * (0.111 if width < 0.13 else 0.34), 0.036 if horizontal else 1, 1))
            p.leg(s, ankle, pole, shoe @ rz(s * yaw))
        carriage = axle + X * (RAIL * s)
        if horizontal:
            f.box((s * RAIL, -0.464, 0.03), (0.064, 1.456, 0.06), "frame")
            f.box((s * RAIL, -0.645, 0.2), (0.035, 1.068, 0.035), "chrome")
            for y in (-0.135, -1.154):
                f.post((s * RAIL, y, 0.052), 0.161, 0.056)
            f.tube((carriage.x, carriage.y, 0.2), carriage, 0.03)
            f.box((carriage.x, carriage.y, 0.2), (0.077, 0.148, 0.071), "rubber")
        else:
            f.item("press-frame", (s * RAIL, 0, 0))
            f.box(carriage, (0.069, 0.087, 0.176), "pad", GUIDE)
        f.tube(carriage, carriage + s * X * 0.192, 0.022, "chrome")
        f.disc(carriage + s * X * 0.129, 0.154, 0.045)
    if horizontal:
        f.post((0, 0.038, 0.045), 0.388, 0.094)
        f.box((0, 0.038, 0.031), (0.76, 0.29, 0.062), "steel")
    return f


def knee(rig, t, *, curl=False):
    p, gear = knee_pose(rig, curl, stroke(t), single=not curl)
    return Frame(p, gear)


def prone_curl(rig, t, *, single=False):
    p = Pose(rig)
    f = Frame(p)
    d = stroke(t)
    p.turn(rx(90))
    p.hips((0, 0, 0.646))
    p.bend("head", rx(-17))
    f.box((0, -0.143, 0.483), (0.453, 0.989, 0.079))
    f.box((0, -0.169, 0.411), (0.088, 1.167, 0.065), "steel")
    for y in (-0.536, 0.262):
        f.box((0, y, 0.032), (0.636, 0.103, 0.064), "rubber")
        f.post((0, y, 0.055), 0.344, 0.066)
    for s in SIDES:
        p.delta[f"thigh{s}"] = rx(87)
        angle = 4 if single and s == -1 else 8 + 105 * d
        p.delta[f"shin{s}"] = rx(87 + angle)
        p.delta[f"foot{s}"] = rx(111 + angle)
        grip = Vector((s * 0.269, -0.861, 0.381))
        straight_wrist(p, s, grip, (s * 0.532, 0.156, -1), -s * X)
        f.tube((0, -0.623, 0.408), (s * 0.269, -0.757, 0.38), 0.023)
        f.tube(grip + 0.109 * Y, grip - 0.094 * Y, 0.018, "rubber")
    k = p.head("shin1")
    lever = k + p.delta["shin1"] @ Vector((0, 0.119, -0.348))
    pivot = Vector((-0.282, k.y, k.z))
    f.tube((0, 0.309, 0.407), pivot, 0.026, "frame")
    f.disc(pivot, 0.072, 0.101)
    f.tube(pivot, Vector((pivot.x, lever.y, lever.z)), 0.026)
    f.disc((0, lever.y, lever.z), 0.016, 0.592, "chrome")
    f.disc((0.126 if single else 0, lever.y, lever.z), 0.054, 0.19 if single else 0.432, "pad")
    return f


def incline_extension(rig, t, *, still=False):
    depth = 0.76 * (1 - stroke(t, True)) if still else 1.11 * rep(t, 0.039, 0.478, 0.532, 0.948)
    return Frame(*extension(rig, depth))


def crossed(p):
    trunk = p.delta["spine"]
    for s in SIDES:
        pt = p.point("spine", (-s * 0.119, -0.214 + s * 0.041, 1.444 + s * 0.057))
        p.hold(s, pt, trunk @ Vector((-s, 0.17, 0.514)), trunk @ Y,
               trunk @ Vector((s * 0.4, -0.57 + s * 0.28, -1)))


def nordic(rig, t, *, reverse=False):
    p = Pose(rig)
    f = Frame(p)
    d = rep(t, 0.042, 0.493, 0.54, 0.957)
    angle = (-42 if reverse else 74) * d
    p.turn(rx(angle))
    for s in SIDES:
        p.delta[f"shin{s}"] = rx(86)
        p.delta[f"foot{s}"] = rx(148)
    p.place("shin1", p.rest("shin1"), Vector((0.108, 0, 0.117)))
    f.box((0, 0.191, 0.022), (0.514, 0.681, 0.044))
    if reverse:
        crossed(p)
    else:
        for s in SIDES:
            f.box((s * 0.249, 0.29, 0.023), (0.045, 0.618, 0.046), "steel")
            f.post((s * 0.249, 0.345, 0.037), 0.213, 0.042)
            shoulder = p.head(f"arm{s}")
            hand = Vector((s * 0.292, shoulder.y - 0.226 + 0.221 * d, max(0.06, shoulder.z - 0.416)))
            straight_wrist(p, s, hand, (s * 0.632, 1, 0), -s * X)
        f.disc((0, 0.345, 0.216), 0.061, 0.469, "pad")
        f.disc((0, 0.345, 0.216), 0.021, 0.551, "chrome")
    return f


def back_machine(rig, t):
    p = Pose(rig)
    f = Frame(p)
    lean = 43 * rep(t, 0.06, 0.44, 0.526, 0.852)
    trunk_lean(p, lean, gaze=0.23)
    p.hips((0, 0, 0.616))
    f.box((0, -0.086, 0.458), (0.47, 0.482, 0.081))
    f.box((0, -0.241, 0.035), (0.671, 0.995, 0.07), "frame")
    f.post((0, 0, 0.058), 0.384, 0.083)
    roller = p.point("spine", (0, 0.19, 1.441))
    f.disc(roller, 0.071, 0.524, "pad")
    f.disc((0, -0.236, 0.747), 0.057, 0.483, "rubber")
    for s in SIDES:
        pivot = Vector((s * 0.311, 0.04, 0.616))
        end = Vector((pivot.x, roller.y, roller.z))
        f.post((pivot.x, pivot.y, 0.058), 0.58, 0.046)
        f.tube(pivot, pivot + X * (0.151 * s), 0.024)
        f.tube(end, roller + s * X * 0.22, 0.019)
        f.disc(pivot, 0.077, 0.095)
        f.tube(pivot, (s * 0.235, -0.236, 0.747), 0.018)
        grip = p.point("spine", (s * 0.337, -0.219, 1.35))
        straight_wrist(p, s, grip, (s * 0.42, 1, -1), -s * X)
        outside = Vector((s * 0.469, end.y, end.z))
        f.tube(pivot + X * (0.151 * s), outside, 0.024)
        f.tube(end, outside, 0.019)
        bar = Vector((outside.x, grip.y, grip.z + 0.092))
        f.tube(outside, bar, 0.019)
        f.tube(bar, grip + Z * 0.076, 0.017)
        f.tube(grip - Z * 0.076, grip + Z * 0.076, 0.018, "rubber")
        p.leg(s, (s * 0.166, -0.521, 0.16), (s * 0.086, -0.384, 1), rz(s * 4))
    return f


for key, options, az in [
    ("wide-stance leg press", dict(width=0.264), 121),
    ("close-stance leg press", dict(width=0.095), 122),
    ("high-foot leg press", dict(high=True), 117),
    ("single leg press", dict(one=True), 93),
    ("horizontal leg press", dict(horizontal=True), 60),
]:
    add(key, leg_press, az=az, el=15 if options.get("one") else 24, side=1 if options.get("one") else None, **options)
add("seated leg curl", knee, curl=True, az=117, el=21)
add("single leg extension", knee, side=1, az=58, el=21)
add("lying leg curl", prone_curl, az=111, el=27)
add("single leg lying leg curl", prone_curl, single=True, side=1, az=116, el=28)
add("back extension", incline_extension, az=117, el=21, frames=81)
add("hyperextension bench hold", incline_extension, still=True, loop=False, az=121, el=22)
add("machine back extension", back_machine, az=114, el=17)
add("nordic hamstring curl", nordic, az=114, el=18, frames=86)
add("reverse nordic curl", nordic, reverse=True, az=59, el=16, frames=76)
