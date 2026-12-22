"""Kneeling supports, cross-body reaches and diagonal crawling steps."""
import math

from mathutils import Vector
from pose import Pose, ease, rep, toe
from squats_pose import curve

from . import add
from .common import Frame, SIDES, X, Y, Z, band_loop, rx, ry, rz, stroke


def palm(p, s, wrist, pole=None, yaw=0, **kwargs):
    """Wrist above the heel of the open palm, four fingertips pointing forward."""
    turn = rz(yaw) @ rx(4)
    p.hold(s, None, turn @ -Y, turn @ -Z, pole or (s * 0.33, 1, 0.04), wrist=wrist, **kwargs)


def kneel(p, s):
    p.delta[f"thigh{s}"] = ry(-s * 4)
    p.delta[f"shin{s}"] = rx(87.8)
    p.delta[f"foot{s}"] = rx(146.5) @ rz(-s * 4)


def position(rig, pelvis=76, shoulder=0.623, head=87, hips=(0, 0, 0.473)):
    p = Pose(rig)
    p.turn(rx(pelvis))
    p.hips(hips)
    pivot = p.head("spine")
    torso = math.degrees(math.acos((shoulder - pivot.z) / 0.46))
    p.bend("spine", rx(torso - pelvis))
    p.bend("head", rx(head - torso))
    return p


def legs(rig, t, *, mode="kick", hold=False, band=False):
    p = position(rig)
    f = Frame(p, hands=SIDES)
    d = stroke(t, hold)
    for s in SIDES:
        palm(p, s, (s * 0.252, -0.56, 0.032), yaw=s * 5)
        kneel(p, s)
    if mode == "side":
        swing = ry(-4 - 64 * d)
        p.delta["thigh1"] = swing @ rx(3)
        p.delta["shin1"] = swing @ rx(87.8)
        p.delta["foot1"] = swing @ rx(146.5 - 35 * d)
    else:
        p.delta["thigh1"] = ry(-4) @ rx(5 + 77 * d)
        p.delta["shin1"] = rx(88 + 80 * d)
        p.delta["foot1"] = rx(146 + 30 * d)
    if band:
        band_loop(f, rolling=True)
    return f


def bird(rig, t, *, hold=False):
    p = position(rig)
    for s in SIDES:
        d = (stroke(t, True) if s == 1 else 0) if hold else rep(t * 2 - (0 if s == 1 else 1),
                                                                  0.048, 0.402, 0.584, 0.964)
        palm(p, s, (s * 0.244, -0.552, 0.032))
        kneel(p, -s)
        if d > 0:
            # Interpolate in the trunk plane and extend the supporting-side
            # arm with the opposite leg. Keep the other two contacts fixed.
            start = {k: v.to_quaternion() for k, v in p.delta.items()}
            direction = (rx(-100) @ -Z).normalized()
            p.hold(s, None, direction, -s * X, (s * 0.22, 0, -1),
                   wrist=p.head(f"arm{s}") + direction * 0.598)
            p.delta[f"thigh{-s}"] = ry(s * 4) @ rx(81)
            p.delta[f"shin{-s}"] = rx(81)
            p.delta[f"foot{-s}"] = rx(106)
            for key in [f"arm{s}", f"forearm{s}", f"hand{s}", f"thigh{-s}", f"shin{-s}", f"foot{-s}"]:
                p.delta[key] = start[key].slerp(p.delta[key].to_quaternion(), d).to_matrix()
            # The heel must rise before the shin can unfold behind the hip.
            p.delta[f"shin{-s}"] = rx(11.5 * math.sin(math.pi * d)) @ p.delta[f"shin{-s}"]
    return Frame(p, hands=SIDES)


def arch(rig, t, *, hold=False):
    d = stroke(t, True) if hold else curve([(0, 0), (0.225, -1), (0.326, -1), (0.74, 1),
                                          (0.825, 1), (1, 0)], t)
    p = position(rig, pelvis=76 - 41 * d, shoulder=0.613 + 0.005 * d, head=83 + 44 * d)
    for s in SIDES:
        kneel(p, s)
        palm(p, s, (s * 0.245, -0.526, 0.032), yaw=s * 6)
    return Frame(p, hands=SIDES)


def diagonal(u, first):
    """One forward step, hold the new support through the other step, then return."""
    begin = 0.012 if first else 0.253
    back = 0.752 if first else 0.513
    fwd, rev = ease((u - begin) / 0.223), ease((u - back) / 0.223)
    return fwd - rev, math.sin(math.pi * (fwd + rev)) ** 2


def bear(rig, t, *, hold=False):
    lift = stroke(t, True) if hold else 1
    hands, feet = {}, {}
    for s in SIDES:
        ahead, up = (0, 0) if hold else diagonal(t, s == 1)
        hands[s] = (s * 0.252, -0.552 - 0.184 * ahead, 0.032 + up * 0.068)
        feet[-s] = Vector((-s * 0.171, 0.408 - 0.184 * ahead, up * 0.059))
    advance = (hands[1][1] + hands[-1][1]) * 0.5 + 0.552
    p = position(rig, pelvis=80, shoulder=0.602 + 0.017 * lift, head=84,
                 hips=(0, advance, 0.469 + 0.048 * lift))
    for s in SIDES:
        palm(p, s, hands[s], yaw=s * 7)
        foot = rx(77)
        ankle = feet[s] - foot @ (toe(s) - p.rest(f"foot{s}"))
        p.leg(s, ankle, (s * 0.068, -0.76, -1), foot)
    return Frame(p, hands=SIDES)


for key, mode in [
    ("donkey kick", "kick"),
    ("glute kickback", "kick"),
    ("glute kickback hold", "kick"),
    ("fire hydrant", "side"),
    ("banded fire hydrant", "side"),
]:
    still = key.endswith("hold")
    add(key, legs, mode=mode, hold=still, band=key in ("donkey kick", "banded fire hydrant"),
        loop=not still, side=1, az=133 if mode == "side" else 112, el=22)
add("bird-dog", bird, frames=105, az=116, el=24)
add("bird dog hold", bird, hold=True, loop=False, az=111, el=23)
add("cat-cow", arch, frames=103, az=106, el=17)
add("cat stretch", arch, hold=True, loop=False, az=112, el=21)
add("bear crawl", bear, frames=98, az=58, el=26)
add("bear plank hold", bear, hold=True, loop=False, az=69, el=17)
