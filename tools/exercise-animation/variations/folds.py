"""Rib and leg motion for balanced holds and two-ended abdominal curls."""

import math
from mathutils import Vector

from core_pose import settle
from pose import ease, lerp, rep
from pulls import grasp
from . import add
from .common import Frame, SIDES, X, Y, Z, arm, hanging_bell, rx, ry, rz, straight_wrist, stroke
from .crunches import body, planted
from .leg_core import long_leg


def fold(rig, t, *, mode):
    a = stroke(t)
    tuck = mode == "tuck"
    high = mode == "v"
    lift = (48 if tuck else 67 if high else 54) * a
    tilt = 6 - (11 if tuck else 52 if high else 44) * a ** 1.32
    p = body(rig, lift, tilt, -4 + 19 * a + 9 * math.sin(math.pi * a))
    for s in SIDES:
        if tuck:
            p.delta[f"thigh{s}"] = rx(-91 - 119 * a) @ ry(s * 2)
            p.delta[f"shin{s}"] = rx(-89 - 7 * a) @ ry(s * 2)
            p.delta[f"foot{s}"] = rx(-65 - 10 * a) @ rz(-s * 9)
        else:
            long_leg(p, s, lerp(-0.3, 66 if high else 54, a), point=36)
    settle(p, ("pelvis", "spine", "thigh-1", "thigh1"), sink=0.0003)
    for s in SIDES:
        if tuck:
            # Fold the limbs together, bringing both hands around the shins.
            sh = p.head(f"arm{s}")
            turn = rx(97 + 145 * a)
            wrist = sh + turn @ (-Z * 0.585)
            leg = p.head(f"shin{s}") + Vector((s * 0.093, -0.139, 0.038))
            wrist = wrist.lerp(leg, ease((a - 0.46) / 0.54))
            p.hold(s, None, turn @ -Z, -s * X, (s, 0, -0.243), wrist=wrist)
        else:
            direction = 97 + (144 if high else 156) * a
            arm(p, s, rx(direction) @ ry(s * 7), rx(direction - 3) @ ry(s * 7))
    return Frame(p, hands=SIDES)


def boat(rig, t, *, straight=False):
    d = rep(t, 0.058, 0.342, 0.658, 0.957)
    lift = 80 - (25 if straight else 31) * d
    p = body(rig, lift, -lift + 8, 7)
    for s in SIDES:
        if straight:
            far = Vector((s * 0.091, -0.448, 0.841))
        else:
            far = Vector((s * 0.109, -0.627, 0.492))
        ankle = Vector((0.131 * s, -0.457, 0.09)).lerp(far, d)
        ankle.y -= (0.213 if straight else 0.088) * math.sin(math.pi * d)
        p.leg(s, ankle, (s * 0.074, -0.31, 1), rx(-93 * d) @ rz(-s * 9 * d))
    settle(p, ("pelvis", "thigh-1", "thigh1"), sink=0.0004)
    for s in SIDES:
        # Keep the foot contacts exact at the seated start and finish.
        p.leg(s, p.head(f"foot{s}") - Z * (p.head("thigh1").z - 0.14) * (1 - d),
              (s * 0.074, -0.31, 1), p.delta[f"foot{s}"])
        knee = p.head(f"shin{s}")
        start = knee + Vector((s * 0.092, 0.111, -0.127))
        shoulder = p.head(f"arm{s}")
        end = shoulder + Vector((-s * 0.017, -0.591, -0.075))
        wrist = start.lerp(end, ease(d))
        p.hold(s, None, (-s * 0.24 * (1 - d), -1, -0.19), -s * X,
               (s * 0.483, 0.92, -0.38), wrist=wrist)
    return Frame(p, hands=SIDES)


add("cocoons", fold, mode="tuck", frames=88, az=62, el=26)
add("jackknife sit-up", fold, mode="knife", az=59, el=24)
add("v ups", fold, mode="v", az=56, el=23)
add("boat pose", boat, frames=96, until=0.65, az=49, el=19)
add("v-sit", boat, straight=True, frames=103, until=0.65, az=55, el=18)


def pull_in(rig, t):
    a = stroke(t)
    p = body(rig, 43 + 14 * a, -29 + 9 * a, 9 + 7 * a)
    p.hips((0, -0.409, 0.587))
    f = Frame(p)
    f.bench()
    for s in SIDES:
        p.leg(s, (s * 0.094, -1.179 + 0.406 * a, 0.293 + 0.267 * a),
              (s * 0.058, -0.49, 1), rx(-43 - 21 * a) @ rz(-s * 9))
        grasp(p, s, (s * 0.155, -0.21, 0.411), rz(-s * 90), (s * 0.55, 1, 0.038))
    return f


def russian(rig, t):
    wave = math.sin(math.tau * t)
    p = body(rig, 49, -34, 5, twist=53 * wave)
    planted(p, 0.586, 0.128)
    f = Frame(p)
    center = Vector((0.368 * wave, -0.094 + 0.095 * wave ** 2, 0.761 - 0.315 * wave ** 2))
    for s in SIDES:
        grip = center + X * (s * 0.072)
        straight_wrist(p, s, grip, (s * 0.91, 0.99, -1.12), -s * X)
    hanging_bell(f, center, X, 0.099)
    return f


add("bench leg pull-in", pull_in, az=56, el=21)
add("kettlebell russian twist", russian, frames=87, az=21, el=29)
