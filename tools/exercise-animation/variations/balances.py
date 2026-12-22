"""Standing balances. Support foot, top leg and hand contacts are independent."""
import math

from mathutils import Vector
from pose import Pose, ease, lerp
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, straight_wrist, stroke
from .standing_core import long_arm
from .tabletop import palm


def prayer(p, *, height=1.31, distance=0.268, spread=0.026, elbows=0.81):
    chest = p.delta["spine"]
    for s in SIDES:
        wrist = p.point("spine", (s * spread, -distance, height))
        p.hold(s, None, chest @ Vector((0, -0.149, 1)), chest @ (-s * X),
               chest @ Vector((s * elbows, 0.006, -1)), wrist=wrist, forearm_roll=43 * s)


def one_leg(rig, angle, shift, back, *, soft=0.826):
    p = Pose(rig)
    p.turn(rx(angle))
    height = 0.09 + math.sqrt(soft ** 2 - (shift + 0.043) ** 2 - back ** 2)
    p.hips((shift, back, height))
    p.leg(-1, (-0.128, 0, 0.09), (-0.051, -1, 0), rz(9.17))
    return p


def tree(rig, t):
    d = stroke(t, True)
    rise = ease((t - 0.161) / 0.434)
    p = one_leg(rig, 0, -0.161 * ease(d / 0.71), 0.023)
    shoe = rx(90 * rise) @ ry(90 * rise) @ rz(-9.17)
    p.leg(1, (0.128 - 0.17 * rise + 0.116 * math.sin(math.pi * rise),
              -0.121 * math.sin(math.pi * rise) - 0.057 * rise, 0.09 + 0.449 * rise),
          (0.091 + rise, -1 + 0.833 * rise, 0), shoe)
    prayer(p, height=1.18 + 0.146 * d, spread=0.026 + 0.095 * (1 - d))
    return Frame(p, hands=SIDES)


def warrior(rig, t):
    d = stroke(t, True)
    p = one_leg(rig, 89 * d, -0.061 - 0.093 * d, 0.026 + 0.187 * d, soft=0.815 + 0.011 * d)
    p.bend("head", rx(-11 * d))
    p.delta["thigh1"] = rx(1 + 87 * d) @ ry(-4)
    p.delta["shin1"] = rx(12 + 79 * d) @ ry(-4)
    p.delta["foot1"] = rx(90 * d ** 1.58) @ rz(-9.17)
    p.elevate(15 * d)
    for s in SIDES:
        direction = rx(-6 - 84 * d) @ -Z
        long_arm(p, s, direction, pole=(0.417 * s, 1 - d, -d))
    return Frame(p, hands=SIDES)


def foot_hold(rig, t, *, dancer=False):
    d = stroke(t, True)
    kick = ease((t - 0.231) / 0.43) if dancer else 0
    p = one_leg(rig, 4 + 31 * kick, -0.109, 0.02 + kick * 0.08)
    p.bend("head", rx(-26 * kick))
    p.delta["thigh1"] = rx(-4 + 9 * d + 62 * kick) @ ry(-3)
    p.delta["shin1"] = rx(101 + 57 * ease(d / 0.617) + 38 * kick) @ ry(-3)
    p.delta["foot1"] = rx(141 + 41 * d + 39 * kick) @ rz(-9.17)
    ankle = p.head("foot1")
    sh = p.head("arm1")
    hand = ankle + Vector((-0.074 if dancer else 0.075, 0.017, 0.041))
    axis = (hand - sh).normalized()
    wrist = sh + axis * min(0.599, (hand - sh).length - 0.085)
    p.hold(1, None, axis, X if dancer else -X, (0.7, 0.924, 0.314), wrist=wrist, forearm_roll=31)
    if dancer:
        long_arm(p, -1, rx(-63 - 48 * d) @ -Z, X, (-0.388, 0.008, -1))
    else:
        straight_wrist(p, -1, (-0.598, -0.231, 1.177), (-1, 0.308, -1), -X)
    f = Frame(p, hands=SIDES if dancer else (1,))
    if not dancer:
        f.rail(-0.598, -0.231, 1.626)
    return f


def moon(rig, t):
    d = stroke(t, True)
    # The upper and lower hip joints stack vertically as the torso opens.
    p = Pose(rig)
    turn = lerp(38, 90, d)
    p.turn(rx(90) @ rz(turn))
    p.hips((0.07 * (1 - d), 0.053, 0.906 + 0.081 * d))
    p.leg(-1, (0, 0, 0.09), (0, -1, 0), rz(9.17))
    p.delta["thigh1"] = rz(20 * (1 - d)) @ rx(42 + 46 * d) @ rz(turn)
    p.delta["shin1"] = rz(20 * (1 - d)) @ rx(49 + 42 * d) @ rz(turn)
    p.delta["foot1"] = rz(20 * (1 - d)) @ rx(47 + 43 * d) @ rz(turn - 9.17)
    p.bend("head", rx(-14 * (1 - d)))
    palm(p, -1, (-0.061, -0.517, 0.181), (-0.12, 1, 0.17), yaw=-5, forearm_roll=-54)
    long_arm(p, 1, (1 - d, 0.01, d), -Y, (0.225, 1, -0.201))
    f = Frame(p, hands=SIDES)
    f.box((-0.061, -0.568, 0.0745), (0.167, 0.289, 0.149), "pad")
    return f


add("tree pose", tree, loop=False, frames=82, az=23, el=8)
add("warrior iii", warrior, side=-1, loop=False, frames=87, az=111, el=15)
add("dancer pose", foot_hold, dancer=True, side=1, loop=False, az=67, el=13, frames=93)
add("standing quad stretch", foot_hold, side=1, loop=False, az=49, el=11)
add("half moon pose", moon, loop=False, frames=84, az=62, el=16)
