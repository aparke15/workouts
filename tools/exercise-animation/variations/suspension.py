"""Suspension training. Solve the body incline on a constant-length strap."""

import math
from mathutils import Vector
from equipment import SHOE_YAW
from pose import Pose, align, lerp
from pulls import grasp, reach
from . import add
from .common import Frame, SIDES, X, Y, Z, arm, rx, ry, rz, stroke
from .inversions import sole_at
from .rows import retract


def arms(p, mode, d):
    a = math.sin(math.pi * d)
    back = mode in ("ring-row", "row", "low")
    face = mode in ("face", "ring-face")
    retract(p, d if back or face else 0)
    for s in SIDES:
        if back:
            upper = rx(-87 + 116 * d) @ ry(-s * (6 + 3 * d))
            fore = rx(-92 - 4 * d - 12 * a)
            turn = 90
        elif face:
            upper = rx(-89 - 14 * d) @ ry(-s * (5 + 71 * d))
            fore = rx(-92 - 48 * d - 17 * a) @ ry(s * (3 + 30 * d))
            turn = 90 if mode == "ring-face" else 172 - 82 * d
        elif mode == "curl":
            upper, fore, turn = rx(-90 - 6 * d), rx(-94 - 118 * d), 0
        elif mode == "fly":
            upper = rx(-88 - 87 * d) @ ry(-s * (5 + 31 * d))
            fore = rx(-92 - 85 * d) @ ry(-s * (5 + 31 * d))
            turn = 90 - 79 * d
        elif mode == "press":
            upper = rx(-88 + 104 * d) @ ry(-s * (12 + 26 * d))
            fore = rx(-93 + 3 * d) @ ry(-s * 11)
            turn = 126
        else:
            upper = rx(-103 - 12 * d)
            fore = rx(-107 - 99 * d)
            turn = 180
        arm(p, s, upper, fore, turn)


def on_feet(rig, pitch, platform):
    """Rotate around the ankles. Both shoe contacts stay fixed."""
    p = Pose(rig)
    ankle = p.head("foot1")
    ankle.x = 0
    foot = Vector((0, 0, platform - sole_at(pitch).z))
    p.root += foot - ankle
    return p, foot


def shoes(p, pitch):
    for s in SIDES:
        p.delta[f"foot{s}"] = rx(pitch) @ rz(-s * math.degrees(SHOE_YAW))


def incline(axis, wrist, length, pushing):
    # The hand follows an arc around the ankle while staying on a sphere
    # about the ceiling anchor. Intersect in the body's sagittal plane.
    a = axis.y * wrist.y + axis.z * wrist.z
    b = axis.z * wrist.y - axis.y * wrist.z
    c = (axis.length_squared + wrist.length_squared - length ** 2) / 2 - axis.x * wrist.x
    fraction = c / math.hypot(a, b)
    assert abs(fraction) <= 1.00001, fraction
    delta = math.acos(min(1, max(-1, fraction)))
    return math.degrees(math.atan2(b, a) + (delta if pushing else -delta))


def collar(grip, tangent, anchor, rings):
    # The ring can roll inside the grip. Its centre must be perpendicular
    # to the shaft through the fist even when the strap approaches obliquely.
    line = anchor - grip
    radial = (line - tangent * tangent.dot(line)).normalized()
    return grip + radial * (0.112 if rings else 0.147)


def handle(f, s, anchor, rings=False):
    grip = f.grip(s)
    tangent = f.pose.delta[f"hand{s}"] @ X
    joint = collar(grip, tangent, anchor, rings)
    if rings:
        f.ball(joint, 0.112, "steel", align(Z, X, joint - grip, tangent), "ring")
        exit_point = joint + (anchor - joint).normalized() * 0.112
    else:
        exit_point = joint
        f.tube(grip - tangent * 0.086, grip + tangent * 0.081, 0.018, "rubber")
        for k in SIDES:
            f.tube(grip + tangent * (k * 0.085), exit_point, 0.01, "band")
    f.tube(exit_point, anchor, 0.014, "rope")


def suspended(rig, t, *, mode):
    d = stroke(t)
    forward = mode in ("press", "triceps")
    low = mode == "low"
    pitch = 52 if forward else -50 if low else -21
    platform = 0.317 if low else 0
    p, foot = on_feet(rig, pitch, platform)
    f = Frame(p)
    start = 33 if forward else -86 if low else -42 if mode == "fly" else -59 if mode == "ring-row" else -52
    y = 0.084 if forward else 0.65 if low else -0.442
    z = 2.427 if forward else 2.012 if low else 2.216
    width = 1.133 if forward else 0.326
    anchor = Vector((width, y, z))
    arms(p, mode, 0)
    rings = mode.startswith("ring") or low
    axis = anchor - foot

    def relative(turn):
        return collar(turn @ (f.grip(1) - foot), turn @ f.pose.delta["hand1"] @ X, axis, rings)

    length = (axis - relative(rx(start))).length
    p, foot = on_feet(rig, pitch, platform)
    f.pose = p
    arms(p, mode, d)
    angle = start
    # Solve the contact and incline together. The extra few iterations
    # prevent an apparent length change when the handles turn at the top.
    for _ in range(15):
        turn = rx(angle)
        updated = incline(axis, turn.transposed() @ relative(turn), length, forward)
        if abs(updated - angle) < 0.0001:
            break
        angle = updated
    assert abs((axis - relative(rx(angle))).length - length) < 0.0001
    p.turn(rx(angle), foot)
    shoes(p, pitch)
    p.bend("head", rx(-angle * 0.135))
    for s in SIDES:
        handle(f, s, Vector((s * width, y, z)), rings)
    if low:
        f.box((0, 0.043, platform / 2), (0.561, 0.416, platform), "pad")
    return f


def under_bar(rig, t):
    d = stroke(t)
    p, foot = on_feet(rig, -46, 0)
    top = -55
    bar = foot + rx(top) @ (p.point("spine", (0, -0.169, 1.368)) - foot)
    width = 0.342
    hand = rx(22 + 14 * d) @ ry(180)
    retract(p, d)
    wrist = bar + X * width - hand @ (p.grip(1) - p.rest("hand1"))
    start = incline(wrist - foot, p.head("arm1") - foot, reach(p), False)
    p.turn(rx(lerp(start, top, d)), foot)
    shoes(p, -46)
    p.bend("head", rx(13))
    f = Frame(p)
    for s in SIDES:
        grasp(p, s, bar + s * X * width, hand, (s * 0.517, 1, -0.267))
        f.rail(s * 0.546, bar.y, bar.z, 0.763)
    f.tube(bar - X * 0.664, bar + X * 0.664, 0.017, "chrome")
    return f


add("inverted row", under_bar, az=121, el=15)
add("ring row", suspended, mode="ring-row", az=121, el=18)
add("rings inverted row", suspended, mode="low", az=112, el=17)
add("ring face pull", suspended, mode="ring-face", az=128, el=19)
add("trx row", suspended, mode="row", az=118, el=16)
add("trx face pull", suspended, mode="face", az=132, el=19)
add("trx bicep curl", suspended, mode="curl", az=61, el=15)
add("trx chest press", suspended, mode="press", az=53, el=16)
add("trx triceps extension", suspended, mode="triceps", az=119, el=14)
add("trx y-fly", suspended, mode="fly", az=149, el=19)
