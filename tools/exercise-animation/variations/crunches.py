"""Abdominal flexion and rotation with feet anchored independently of the chest."""

import math
from mathutils import Vector
from core_pose import curl, settle
from pose import lerp
from pulls import grasp, reach

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, straight_wrist, stroke
from .presses import decline


def temples(p):
    # The fingers follow the sides of the head. Keep the elbows open as
    # the rib cage turns rather than pulling them forward to meet a knee.
    turn = p.delta["head"]
    for s in SIDES:
        wrist = p.point("head", (0.173 * s, -0.148, 1.625))
        p.hold(s, None, turn @ Vector((-s * 0.427, 0.715, 0.624)), turn @ (-s * X),
               p.delta["spine"] @ Vector((s, -0.424, -0.114)), wrist=wrist, forearm_roll=s * 35)


def body(rig, lift, tilt, nod, *, twist=0, bend=0):
    p = curl(rig, tilt, lift, nod)
    axis = p.delta["spine"]
    p.bend("spine", axis @ ry(bend) @ rz(twist) @ axis.transposed())
    p.hips((0, 0, 0.14))
    return p


def planted(p, feet=0.391, wide=0.158):
    # Skin contact shifts from the sacrum to the sitting bones as the
    # torso rises. Replant the shoes after settling the contact patch.
    for attempt in range(2):
        for s in SIDES:
            p.leg(s, (s * wide, -feet, 0.09), (s * 0.128, -0.412, 1), rz(s * 4))
        if not attempt:
            settle(p, ("pelvis", "thigh1", "thigh-1", "spine", "head"), sink=0.0003)


def overhead_weight(f):
    p = f.pose
    sh = p.head("arm1")
    width = 0.061
    z = sh.z + math.sqrt(reach(p) ** 2 - (sh.x - width - 0.006) ** 2 - 0.072 ** 2) + 0.085
    middle = Vector((0, sh.y - 0.075, z))
    f.tube(middle - X * 0.201, middle + X * 0.201, 0.017, "chrome")
    for s in SIDES:
        grasp(p, s, middle + X * (s * width), ry(180), (s * 0.63, -1, -0.2))
        f.disc(middle + s * 0.161 * X, 0.089, 0.064)
        f.disc(middle + s * 0.194 * X, 0.031, 0.009, "steel")


def rise(rig, t, *, weight=False):
    a = stroke(t)
    p = body(rig, 82 * a, 4 - 69 * a ** 1.48, -6 + 19 * math.sin(math.pi * a) + 7 * a)
    planted(p)
    f = Frame(p, hands=() if weight else SIDES)
    if weight:
        overhead_weight(f)
    else:
        temples(p)
    return f


def across(rig, t, *, cycle=False):
    lead = 1 if t < 0.5 else -1
    a = stroke((2 * t) % 1)
    if cycle:
        p = body(rig, 18 + 16 * a, 7, 15, twist=-lead * 33 * a)
        for s in SIDES:
            if s == lead:
                p.delta[f"thigh{s}"] = rx(-180 + 78 * a) @ ry(s * 3)
                p.delta[f"shin{s}"] = rx(-90 - 7 * a) @ ry(s * 3)
                p.delta[f"foot{s}"] = rx(-65 - 7 * a) @ rz(-s * 9)
            else:
                p.delta[f"thigh{s}"] = rx(-180 - 35 * a) @ ry(s * 3)
                p.delta[f"shin{s}"] = rx(-90 - 14 * a) @ ry(s * 3)
                p.delta[f"foot{s}"] = rx(-65 - 14 * a) @ rz(-s * 9)
        settle(p, ("pelvis", "spine", "thigh-1", "thigh1"), sink=0.0003)
    else:
        p = body(rig, 32 * a, 4 + 2 * a, -6 + 24 * a, twist=-lead * 37 * a)
        planted(p)
    temples(p)
    return Frame(p, hands=SIDES)


def heels(rig, t):
    wave = math.sin(math.tau * t)
    p = body(rig, 16, 6, 15, bend=24 * wave)
    planted(p, 0.292, 0.172)
    for s in SIDES:
        target = p.head(f"foot{s}") + Vector((s * 0.0348, 0.055, -0.008))
        sh = p.head(f"arm{s}")
        axis = target - sh
        span = min(reach(p), axis.length - 0.224 + 0.049 * max(0, wave * s))
        wrist = sh + axis.normalized() * span
        p.hold(s, None, axis, -s * X, (s, 0, 0.31), wrist=wrist)
    return Frame(p, hands=SIDES)


def sloping(rig, t):
    f = decline(rig)
    a = stroke(t)
    f.pose.bend("spine", rx(34 * a))
    f.pose.bend("head", rx(-5 + 22 * a))
    f.open_hands = SIDES
    temples(f.pose)
    return f


def wall(rig, t):
    a = stroke(t)
    p = body(rig, 32 * a, 5 + 2 * a, -6 + 22 * a)
    f = Frame(p)
    # Thighs vertical with the soles flush against the wall.
    for s in SIDES:
        p.delta[f"thigh{s}"] = rx(-180)
        p.delta[f"shin{s}"] = rx(-90)
        p.delta[f"foot{s}"] = rx(-90) @ rz(-s * 9.17)
    sole = p.head("foot1").y - 0.09
    f.box((0, sole - 0.027, 0.468), (0.937, 0.054, 0.936), "guide")
    plate = p.point("spine", (0, -0.178, 1.298))
    axis = p.delta["spine"] @ -Y
    f.disc(plate, 0.163, 0.049, axis=axis)
    f.disc(plate, 0.05, 0.053, "steel", axis)
    for s in SIDES:
        grip = plate + s * 0.15 * X
        straight_wrist(p, s, grip, (s, 0.056, -0.1), -s * X)
    return f


add("sit-ups", rise, az=56, el=21, frames=82)
add("straight-arm sit-up", rise, weight=True, az=49, el=18, frames=88)
add("bicycle crunch", across, cycle=True, az=41, el=32, frames=108)
add("cross-body crunch", across, az=29, el=31, frames=112)
add("heel touches", heels, az=26, el=36, frames=83)
add("decline crunch", sloping, az=62, el=25)
add("weighted wall crunch", wall, az=74, el=22)
