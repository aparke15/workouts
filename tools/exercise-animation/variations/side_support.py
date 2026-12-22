"""Side planks with a stacked, elevated or suspended foot contact."""

import math
from functools import lru_cache
from mathutils import Vector

from exercises.side_plank import ELBOW, WRIST, lying, support
from pose import Pose, lerp, rep, solve
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke

# Contact heights and the straight body angle depend only on the rest rig.
ground = lru_cache(maxsize=1)(support)


def forearm(p):
    elbow = Vector((0, 0, ELBOW))
    length = p.length("forearm1", "hand1")
    wrist = Vector((math.sqrt(length ** 2 - (WRIST - ELBOW) ** 2), 0, WRIST))
    p.hold(-1, None, X, Y, elbow - (p.head("arm-1") + wrist) / 2, wrist=wrist)
    turn = p.delta["pelvis"]
    p.hold(1, p.point("pelvis", (0.198, -0.056, 1.017)), turn @ Vector((-0.25, -1, 0.055)),
           turn @ -X, turn @ Vector((0.871, 0.721, 0.029)))


def stacked(rig, t, *, mode):
    placed, low, high, _, _ = ground(rig)
    if mode == "dip":
        d = 1 - stroke(t)
    elif mode == "hold":
        d = rep(t, 0.026, 0.223, 0.817, 0.984)
    else:
        d = 1
    p = placed(lerp(low + 0.44, high, d))
    forearm(p)
    if mode != "dip":
        a = rep(t, 0.244, 0.424, 0.665, 0.809) if mode == "hold" else stroke(t)
        p.bend("thigh1", rx(34 * a))
    return Frame(p)


def support_pose(rig, angle, contact, kind):
    p = Pose(rig)
    body = lying(angle)
    p.turn(body)
    if kind == "straps":
        stagger = Vector((0.111, 0.006, 0.061))
        delta = stagger - body @ (0.085 * X)
        along = abs(delta.dot(body @ Z))
        span = math.sqrt(0.829 ** 2 - delta.length_squared + along ** 2) - along
        p.hips(contact + body @ (Z * span))
        for s in SIDES:
            shoe = contact + stagger * s
            p.leg(s, shoe, X, lying(7) @ rz(-s * 9))
    else:
        # Inner thigh or inner edge of the shoe bears on the pad.
        p.delta["thigh1"] = body @ ry(2.9)
        p.delta["shin1"] = body @ ry(2.9)
        if kind == "knee":
            p.place("thigh1", p.rest("shin1"), contact)
            p.delta["shin1"] = lying(0) @ rx(88)
            p.delta["foot1"] = lying(0) @ rx(111) @ rz(-9)
        else:
            p.place("shin1", p.rest("foot1"), contact)
            p.delta["foot1"] = lying(0) @ rz(-9)
    return p


@lru_cache(maxsize=3)
def support_line(rig, kind):
    contact = Z * {"knee": 0.501, "foot": 0.499, "straps": 0.301}[kind]

    def shoulder(angle):
        return support_pose(rig, angle, contact, kind).head("arm-1")

    upright = ELBOW + Pose(rig).length("arm1", "forearm1") * 0.999
    straight = solve(lambda x: shoulder(x).z - upright, -2, 32, 20)
    contact.y = -shoulder(straight).y
    return straight, contact


def elevated(rig, t, *, kind="foot", pause=False):
    d = rep(t, 0.03, 0.296, 0.685, 0.968) if pause else stroke(t)
    high, contact = support_line(rig, kind)
    depth = {"foot": 12.8, "knee": 24, "straps": 16.4}[kind]
    angle = high - depth * (1 - d)
    p = support_pose(rig, angle, contact, kind)
    # Fold at the waist, retaining the exact upper arm length to the elbow.
    base = p.head("spine")
    elbow = Z * ELBOW
    length = p.length("arm1", "forearm1") * 0.999
    offset = p.rest("arm-1") - p.rest("spine")
    ribs = solve(lambda x: (base + lying(x) @ offset - elbow).length - length, angle - 1, angle + 66, 24)
    p.bend("spine", lying(ribs) @ lying(angle).transposed())
    p.bend("head", lying(lerp(ribs, high, 0.46)) @ lying(ribs).transposed())
    forearm(p)
    f = Frame(p)
    if kind == "straps":
        for s in SIDES:
            ankle = p.head(f"foot{s}")
            bottom = ankle + Vector((0.034, 0.045, -0.064))
            knot = bottom + Z * 0.277
            f.tube(knot, knot + Z * 0.976, 0.012, "frame")
            f.tube(knot, knot + Z * 0.07, 0.015, "band")
            for k in SIDES:
                f.tube(knot, bottom + k * Y * 0.132, 0.011, "frame")
            f.tube(bottom - Y * 0.132, bottom + Y * 0.132, 0.015, "rubber")
    else:
        f.bench((0, contact.y + (0.104 if kind == "knee" else 0.032), 0), 90)
        # Keep the floating leg under the pad and inside the frame posts.
        hip = p.head("thigh-1")
        z = lerp(0.073, 0.122 if kind == "knee" else 0.247, d)
        far = math.sqrt(0.828 ** 2 - (z - hip.z) ** 2)
        p.leg(-1, (0, hip.y + far, z), X, lying(0) @ rz(9))
    return f


add("side plank dips", stacked, mode="dip", az=47, el=17)
add("side plank with leg lift", stacked, mode="lift", side=1, az=52, el=17)
add("side plank leg lift hold", stacked, mode="hold", side=1, az=54, el=17, frames=111, until=0.66)
add("copenhagen plank raises", elevated, side=1, az=56, el=16)
add("bent-knee copenhagen raises", elevated, kind="knee", side=1, az=61, el=22)
add("copenhagen plank", elevated, pause=True, side=1, az=57, el=15, frames=99, until=0.6)
add("trx side plank", elevated, kind="straps", pause=True, az=54, el=16, frames=101, until=0.6)
