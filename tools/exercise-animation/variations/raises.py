"""Rows to the collar, raises, shrugs, anti-rotation presses and halos."""
import math
from mathutils import Vector
from grips import arm_arc
from pose import Pose, ease, lerp, rep
from presses_pose import seated
from presses_props import UPRIGHT, bench_at
from pulls import grasp

from . import add
from .arms import prone_bench
from .common import arm, cable_handle, connection, hinge, pulley, relaxed, rx, ry, rz, stroke
from .presses import smith
from .scene import Frame, SIDES, X, Y, Z


def vertical_row(rig, t, *, tool):
    lift = stroke(t)
    p = Pose(rig)
    p.elevate(9 * lift)
    f = Frame(p)
    width = {"bar": 0.247, "dumbbell": 0.244 + 0.077 * lift, "cable": 0.239,
             "ez": 0.225, "smith": 0.204}[tool]
    depth = -0.17 if tool == "smith" else -0.157 - 0.079 * lift
    center = Vector((0, depth, lerp(0.843, 1.37, lift)))
    for s in SIDES:
        # Wrists stay below the elbows as the upper arms open.
        hand = rx(-8 - 36 * lift) @ rz(157 * s if tool == "ez" else 180)
        grasp(p, s, center + s * X * width, hand, (s, -0.12, 0.53 * lift), pronated=True)
        if tool == "dumbbell":
            f.weight(s)
    if tool == "ez":
        f.ez_bar(center, -8 - 36 * lift, width)
    elif tool == "cable":
        cable_handle(f, pulley(f, (0, -0.941, 0.129), 1.61), center)
    elif tool != "dumbbell":
        f.bar()
        if tool == "smith":
            smith(f, depth, 1.84, center.z)
    return f


def shrug(rig, t, *, tool):
    lift = rep(t, 0.052, 0.387, 0.551, 0.941)
    prone = tool == "dumbbell"
    f = prone_bench(rig, 32, 0.828) if prone else Frame(Pose(rig))
    p = f.pose
    p.elevate(-1.5 + 16.5 * lift)
    if prone:
        for s in SIDES:
            p.bend(f"scapula{s}", rz(s * lift * 7))
    for s in SIDES:
        if tool in ("dumbbell", "plate"):
            arm(p, s, ry(-s * 7), rx(-2) @ ry(-s * 7))
        else:
            shoulder = p.head(f"arm{s}")
            width = 0.302
            wrist = Vector((s * width, -0.164, shoulder.z))
            wrist.z -= math.sqrt(0.603 ** 2 - (wrist - shoulder).length_squared)
            hand = rx(-14) @ rz(s * (157 if tool == "ez" else 180))
            grip = wrist + hand @ (p.grip(s) - p.rest(f"hand{s}"))
            grasp(p, s, grip, hand, (0, 1, 0.12), limit=0.999, pronated=True)
        if prone:
            f.weight(s)
        if tool == "plate":
            pivot = Vector((s * 0.438, -0.723, 0.724))
            f.rail(pivot.x, pivot.y, pivot.z, 0.493)
            grip = f.grip(s)
            far = Vector((s * 0.438, grip.y, grip.z))
            f.tube(pivot, far, 0.029, "steel")
            f.tube(far, grip, 0.018)
            f.tube(grip - Y * 0.093, grip + Y * 0.093, 0.017, "rubber")
            horn = pivot.lerp(far, 0.65) + X * (s * 0.097)
            f.disc(horn, 0.174, 0.076)
            f.disc(horn, 0.022, 0.246, "chrome")
    if tool == "ez":
        f.ez_bar((f.grip(1) + f.grip(-1)) / 2, -14, abs(f.grip(1).x))
    if tool == "smith":
        f.bar()
        smith(f, f.grip(1).y, 1.684, f.grip(1).z)
    return f


def front(rig, t, *, tool):
    lift = stroke(t)
    p = Pose(rig)
    f = Frame(p)
    p.elevate(6.5 * lift)
    bend = -10 - 73 * lift
    for s in SIDES:
        outward = ry(-s * (6 if tool == "ez" else 1))
        twist = 155 if tool == "ez" else 178
        arm_arc(p, s, rx(bend) @ outward, rx(bend - 9) @ outward,
                rx(bend - 9) @ rz(-s * twist), twist)
    center = (f.grip(1) + f.grip(-1)) / 2
    if tool == "ez":
        f.ez_bar(center, bend - 9, f.grip(1).x)
    else:
        cable_handle(f, pulley(f, (0, 0.546, 0.124), 1.488), center)
    return f


def lateral(rig, t, *, single=False):
    lift = stroke(t)
    p = seated(rig, UPRIGHT)
    f = Frame(p, bench_at(UPRIGHT))
    f.box((0, 0.412, 0.044), (1.105, 0.113, 0.088), "frame")
    for s in SIDES:
        angle = lerp(10, 83, lift if not single or s == 1 else 0)
        plane = ry(-s * angle)
        arm(p, s, plane, plane @ rx(-86))
        sh = p.head(f"arm{s}")
        elbow = p.head(f"forearm{s}")
        start = Vector((sh.x, 0.406, sh.z))
        f.post((start.x, start.y, 0.071), start.z - 0.071, 0.074)
        f.disc(start, 0.059, 0.124, "steel", Y)
        pad = elbow + plane @ X * (s * 0.099)
        rear = Vector((pad.x, start.y, pad.z))
        f.tube(start, rear, 0.027, "steel")
        f.tube(rear, pad - Y * 0.356, 0.021, "frame")
        f.tube(pad + Y * 0.034, pad - Y * 0.197, 0.055, "rubber")
        f.tube(pad - Y * 0.356, f.handle(s), 0.019)
        horn = rear + Y * 0.14
        f.disc(horn, 0.148, 0.065, axis=Y)
        f.disc(horn, 0.023, 0.287, "chrome", Y)
    return f


def cuff(rig, t, *, band=False):
    p = Pose(rig)
    f = Frame(p)
    relaxed(p, -1)
    # A right angle at the elbow. The humerus turns in its socket, with
    # neither the elbow nor the anchor following the hand.
    angle = lerp(-47, 49, stroke(t))
    top = ry(-7) @ rx(-7) @ rz(angle)
    arm(p, 1, top, rz(angle) @ rx(-90))
    at = (-0.875, -0.467, 1.161)
    if band:
        f.rail(*at[:2], 1.434, 0.441)
        connection(f, at, f.handle(1))
    else:
        anchor = pulley(f, at, 1.605)
        f.tube(anchor, f.handle(1), 0.007, "chrome")
        f.tube(f.grip(1) + Z * 0.083, f.grip(1) - Z * 0.083, 0.015, "rubber")
    return f


def pull_apart(rig, t):
    p = Pose(rig)
    f = Frame(p)
    lift = stroke(t)
    phi = lerp(4, 81.5, lift)
    for s in SIDES:
        p.bend(f"scapula{s}", rz(s * 6 * lift))
        upper = rz(s * phi) @ rx(-82)
        fore = rz(s * (phi - 4.5)) @ rx(-86)
        arm(p, s, upper, fore, 180)
    connection(f, f.handle(1), f.handle(-1), 0.015)
    return f


def pallof(rig, t, *, band):
    f = Frame(hinge(rig, 0, (0, 0.057, 0.898), width=0.204))
    p = f.pose
    u = rep(t, 0.045, 0.369, 0.624, 0.94)
    point = Vector((0, -0.254 - 0.285 * u, 1.337))
    for s in SIDES:
        p.hold(s, point + s * Z * 0.044, -Y, -s * X, (s * 0.905, 0.25, -1))
    at = (-1.157, -0.473, point.z)
    if band:
        f.rail(*at[:2], 1.7, 0.482)
        connection(f, at, point)
    else:
        outlet = pulley(f, at)
        f.tube(outlet, point, 0.006, "chrome")
        f.tube(point - Z * 0.137, point + Z * 0.137, 0.016, "rubber")
    return f


for tool in ("barbell", "ez-bar", "cable", "dumbbell", "smith machine"):
    add(tool + " upright row", vertical_row, tool={"barbell": "bar", "ez-bar": "ez",
        "smith machine": "smith"}.get(tool, tool), az=28 if tool == "smith machine" else 36, el=18)
add("chest supported dumbbell shrug", shrug, tool="dumbbell", az=145, el=27)
add("ez-bar shrug", shrug, tool="ez", az=151, el=20)
add("smith machine shrug", shrug, tool="smith", az=148, el=21)
add("plate-loaded shrug", shrug, tool="plate", az=147, el=21)
add("ez-bar front raise", front, tool="ez", az=55, el=17)
add("cable front raise", front, tool="cable", az=51, el=18, variant="straight bar")
add("straight-bar cable front raise", front, tool="cable", az=59, el=16, frames=76)
add("plate-loaded lateral raise", lateral, az=27, el=22)
add("single-arm plate-loaded lateral raise", lateral, single=True, side=1, az=33, el=22)
add("band shoulder external rotation", cuff, band=True, side=1, az=34, el=32)
add("cable external rotation", cuff, az=37, el=31, side=1)
add("band pull apart", pull_apart, az=148, el=23)
add("banded pallof press", pallof, band=True, az=34, el=16)
add("cable pallof press", pallof, band=False, az=38, el=16)
