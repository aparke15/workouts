"""Slide a heel up a doorway or swing both legs up a full wall."""
import math

from mathutils import Vector
from core_pose import settle
from pose import Pose, ease, lerp
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, rz, stroke
from .leg_core import back
from .mat import reach, shoe, sole_height
from .seated_folds import extend


WALL = -0.226


def slide(p, s, ratio, pitch):
    # Measure support perpendicular to the wall, then calculate the
    # maximum vertical reach of the ankle at this distance from the hip.
    turn = rx(pitch)
    hip = p.head(f"thigh{s}")
    tip = Vector((s * 0.132, WALL + sole_height(rx(90) @ turn), hip.z))
    tip.z += math.sqrt(0.829 ** 2 - (tip - hip).length_squared) * ratio
    p.leg(s, tip, (s * 0.088, 1, 0.209), shoe(turn, s))


def doorway(rig, t):
    d = stroke(t, True)
    p = back(rig)
    extend(p, -1, width=0.156)
    slide(p, 1, 0.549 + 0.451 * d, -139 - 39 * d)
    f = Frame(p, hands=SIDES)
    for s in SIDES:
        reach(p, s, (0.643 * s, 0.145, 0.054), (s, -1, -0.048), Z,
              elbow=(s * 0.59, 1, 0.07), roll=-42)
    # Face the default camera into the doorway to keep both legs visible.
    p.turn(rz(180), Vector())
    f.box((-0.291, -WALL + 0.024, 0.584), (0.591, 0.048, 1.168), "guide")
    return f


def swing_legs(p, d, pivot):
    for s in SIDES:
        turn = rz(-90 * (1 - pivot)) @ rx(-165 * d)
        hip = p.head(f"thigh{s}")
        tip = Vector((-0.483, 0.096 - s * 0.142, 0.09))
        tip.x = lerp(tip.x, s * 0.132, d)
        close = WALL + sole_height(rx(90) @ turn)
        tip.y = max(close, lerp(tip.y, close, d))
        tip.z = hip.z
        high = math.sqrt(0.828 ** 2 - (tip - hip).length_squared)
        tip.z = max(sole_height(turn), lerp(0.09, hip.z + high, d))
        pole = rz(-90 * (1 - pivot)) @ Vector((s * 0.11, -0.217 + 1.217 * d, 1 - 0.78 * d))
        p.leg(s, tip, pole, shoe(turn, s))


def wall(rig, t):
    swing = ease((t - 0.061) / 0.586)
    pivot = ease((t - 0.031) / 0.548)
    lower = ease((t - 0.052) / 0.583)
    spread = ease((t - 0.135) / 0.584)
    p = Pose(rig)
    yaw = rz(-90 * (1 - pivot))
    p.turn(yaw @ rx(-12 - 84 * lower))
    p.hips((0, 0.096 * (1 - pivot), 0.13))
    p.bend("spine", yaw @ rx(8 - 2 * lower) @ yaw.transposed())
    p.bend("head", yaw @ rx(11 - 17 * lower + 17 * math.sin(lower * math.pi)) @ yaw.transposed())
    swing_legs(p, swing, pivot)
    settle(p, ("pelvis", "thigh1", "thigh-1", "spine", "head"), sink=0.0003)
    swing_legs(p, swing, pivot)
    for s in SIDES:
        sh = p.head(f"arm{s}")
        start = sh + yaw @ Vector((0.029 * s, 0.158, -0.559))
        goal = sh + Vector((0.577 * s, -0.094, -0.077))
        wrist = start.lerp(goal, spread)
        wrist.z = max(wrist.z, 0.055 + 0.065 * (1 - spread) + 0.038 * math.sin(spread * math.pi))
        direction = Vector((s, 0.123 - 0.278 * spread, -0.35 + 0.297 * spread))
        palm = Y.lerp(Z, spread)
        reach(p, s, wrist, direction, palm, elbow=(s * 0.451, 1, 0.063), roll=-32)
    f = Frame(p, hands=SIDES)
    p.turn(rz(180), Vector())
    f.box((0, -WALL + 0.024, 0.576), (1.454, 0.048, 1.152), "guide")
    return f


add("wall hamstring stretch", doorway, loop=False, side=1, az=44, el=29, frames=83)
add("legs-up-the-wall pose", wall, loop=False, az=44, el=29, frames=113)
