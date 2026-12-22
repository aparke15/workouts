"""Inverted presses and straight-arm balances on spread fingers."""
import math

from mathutils import Vector
from equipment import SHOE_PROFILE, SHOE_YAW
from pose import Pose, ease, lerp, rep
from squats_pose import Foot

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .planks import trunk
from .tabletop import palm


def pike(rig, t, *, steep=False):
    d = rep(t, 0.035, 0.462, 0.516, 0.946)
    p = Pose(rig)
    foot = Foot(rig, 1, 0.144, -7)
    ankle, _ = foot.place(0.253, pitch=33 if steep else 21)
    opening = lerp(23 if steep else 31, 43 if steep else 41, d)
    back = ankle.y - 0.827 * math.sin(math.radians(opening))
    high = ankle.z + 0.827 * math.cos(math.radians(opening))
    width = 0.288 if steep else 0.263
    y = -0.548 if steep else -0.647
    # Solve the upper endpoint from the two radii about wrist and hip.
    length = math.hypot(back - y, high - 0.032)
    reach2 = 0.596 ** 2 - (width - 0.236) ** 2
    spread = math.degrees(math.acos((length ** 2 + 0.567 ** 2 - reach2) / (2 * length * 0.567)))
    top = 90 + math.degrees(math.atan2(high - 0.032, back - y)) - spread
    angle = lerp(top, 147 if steep else 146, d)
    p.turn(rx(angle))
    p.hips((0, back, high))
    p.bend("head", rx(lerp(11, -12, d)))
    for s in SIDES:
        point, shoe = Foot(rig, s, 0.144, -7).place(0.253, pitch=33 if steep else 21)
        p.leg(s, point, (s * 0.081, -1, -0.07), shoe)
        palm(p, s, (width * s, y, 0.032), (0.721 * s, 1, 0.235), yaw=s * 11, forearm_roll=s * 71)
    return Frame(p, hands=SIDES)


def upside_down(rig, t, *, hold=False):
    if hold:
        d = ease((t - 0.185) / 0.416)
        height = 0.604 + d * 0.021
        center = lerp(0.128, -0.013, d)
        tilt = lerp(121, 183.4, d)
        width = 0.246
    else:
        d = rep(t, 0.035, 0.46, 0.503, 0.957)
        height = lerp(0.625, 0.344, d)
        center = -0.113 * d
        tilt = 180 - 4.6 * d
        width = 0.288
    p = trunk(rig, (0, center, height), 90 - tilt)
    p.bend("head", rx(-20 - (4 if hold else 10) * d))
    f = Frame(p, hands=SIDES)
    if hold:
        f.box((0, -0.253, 1.115), (0.846, 0.034, 2.23), "guide")
    for s in SIDES:
        if hold:
            leg = ease((t - (0.044 if s == 1 else 0.185)) / (0.47 if s == 1 else 0.441))
            angle = lerp(33, 185, leg)
            knee = (10 if s == 1 else 20) * math.sin(leg * math.pi)
            p.delta[f"thigh{s}"] = rx(angle - knee) @ ry(s * 2.7)
            p.delta[f"shin{s}"] = rx(angle + knee) @ ry(s * 2.7)
            p.delta[f"foot{s}"] = rx(lerp(42, 212, leg)) @ rz(-s * 7)
        else:
            p.delta[f"thigh{s}"] = rx(180 - 4 * d) @ ry(2.72 * s)
            p.delta[f"shin{s}"] = rx(180 - 4 * d) @ ry(2.72 * s)
            p.delta[f"foot{s}"] = rx(211 - 4 * d) @ rz(-s * 8)
        palm(p, s, (s * width, 0, 0.032), (s * 0.62, 1, 0.18),
             yaw=s * 8, forearm_roll=64 * s)
    return f


def planche_pose(rig, lean, angle, pitch, yaw, hands=0.264):
    height = 0.032 + math.sqrt(0.599 ** 2 - (hands - 0.236) ** 2 - lean ** 2)
    p = trunk(rig, (0, -lean, height), angle)
    for s in SIDES:
        p.delta[f"thigh{s}"] = p.delta["thigh1"] @ ry(2.63 * s)
        p.delta[f"shin{s}"] = rx(90 - angle) @ ry(2.63 * s)
        p.delta[f"foot{s}"] = rx(pitch) @ rz(-s * math.degrees(SHOE_YAW))
        palm(p, s, (s * hands, 0, 0.032), (s * 0.29, 0.91, 0.1),
             yaw=s * yaw, forearm_roll=69 * s)
    return p


def sole_at(pitch):
    toe_line = [rx(pitch) @ Vector((0, y - math.copysign(radius, pitch), z - 0.09))
                for z, _, y, _, radius in SHOE_PROFILE]
    return min(toe_line, key=lambda v: v.z)


def balance_hold(rig, t, *, grounded=False):
    d = stroke(t, True)
    if grounded:
        # Pivot on the fronts of the shoes. As the heels rise the ankle and
        # shoulders advance together. The hands and toe contacts are fixed.
        pitch = lerp(42, 109, d)
        sole = sole_at(pitch)
        lean = 0.124 + sole.y
        for _ in range(5):
            height = 0.032 + math.sqrt(0.599 ** 2 - 0.028 ** 2 - lean ** 2)
            angle = math.degrees(math.asin((height + sole.z) / 1.4))
            lean = 1.4 * math.cos(math.radians(angle)) + (rx(pitch) @ Vector((0, -0.199, -0.072))).y - 1.22
    else:
        # At the end, place the centre of mass over the heel of the palms.
        lean = lerp(0.22, 0.447, d)
        pitch = lerp(104, 146, d)
        height = 0.032 + math.sqrt(0.599 ** 2 - 0.028 ** 2 - lean ** 2)
        toe_level = -sole_at(pitch).z
        angle = math.degrees(math.asin((height - toe_level) * (1 - d) / 1.4))
    p = planche_pose(rig, lean, angle, pitch, 74 if grounded else 86)
    return Frame(p, hands=SIDES)


add("pike push ups", pike, az=63, el=17)
add("bodyweight overhead press", pike, steep=True, az=52, el=16)
add("handstand hold", upside_down, hold=True, loop=False, az=112, el=9, frames=88)
add("handstand push ups", upside_down, az=67, el=13, frames=81)
add("planche", balance_hold, loop=False, az=69, el=14)
add("planche lean", balance_hold, grounded=True, loop=False, az=64, el=17)
