"""Reverse supports on fixed heels or flat feet, plus a travelling crab crawl."""

import math
from mathutils import Vector

from equipment import SHOE_YAW
from pose import Pose, ease, lerp, rep
from squats_pose import curve
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .inversions import sole_at
from .tabletop import palm


def seat_to_table(rig, hips, high, nod=18):
    # Both ends of the trunk move when the hips come off the floor. Solve
    # its angle before the elbows and knees so that it keeps its full length.
    p = Pose(rig)
    angle = math.degrees(math.asin((high - hips.z) / 0.567))
    p.turn(rx(-90 + angle))
    p.hips(hips)
    p.bend("head", rx(nod))
    return p


def long_line(rig, t, *, mode):
    heel_z = -sole_at(-57).z
    length = 0.567 + math.sqrt(0.829 ** 2 - 0.039 ** 2)
    high = 0.629
    end = -math.sqrt(length ** 2 - (high - heel_z) ** 2) - 0.019
    if mode == "hold":
        a = rep(t, 0.042, 0.316, 0.664, 0.961)
        high = lerp(0.559, high, a)
        hip_z = lerp(0.147, high - 0.567 * (high - heel_z) / length, a)
    else:
        if mode == "dip":
            high -= 0.253 * stroke(t)
        hip_z = high - 0.567 * (high - heel_z) / length
    hip_y = end + math.sqrt(0.829 ** 2 - 0.039 ** 2 - (hip_z - heel_z) ** 2)
    p = seat_to_table(rig, Vector((0, hip_y, hip_z)), high, 11)
    for s in SIDES:
        shoe = rx(-57) @ rz(-s * math.degrees(SHOE_YAW))
        p.leg(s, (s * 0.124, end, heel_z), (0, -0.37, 1), shoe)
        if mode == "kick":
            d = stroke((t * 2) % 1) if (t < 0.5) == (s == 1) else 0
            p.bend(f"thigh{s}", rx(-36 * d))
            p.bend(f"foot{s}", rx(19 * d))
        palm(p, s, (s * 0.264, 0, 0.032), (s * 0.23, 1, 0.06), yaw=24 * s)
    return Frame(p, hands=SIDES)


def walk_step(phase, lead):
    u = 2 * phase - (0 if lead else 1)
    return Vector((0, -0.197 * ease((u - 0.144) / 0.712), 0.076 * rep(u, 0.04, 0.427, 0.577, 0.959)))


def table(rig, t, *, mode):
    walk = mode == "walk"
    twist = mode == "reach"
    dip = mode == "dip"
    if walk:
        up = 1
    elif dip:
        up = 1 - stroke(t)
    elif twist:
        up = stroke((2 * t) % 1)
    elif mode == "pulse":
        up = curve([(0, 0), (0.199, 1), (0.347, 0.745), (0.477, 1), (0.628, 0.745),
                    (0.771, 1), (0.818, 1), (0.979, 0)], t)
    else:
        up = rep(t, 0.039, 0.309, 0.68, 0.965)
    progress = 1 - abs(2 * t - 1)
    travel = {s: walk_step(progress, s == 1) if walk else Vector() for s in SIDES}
    y = 0.5 * (travel[1].y + travel[-1].y)
    z = lerp(0.155 if dip or twist else 0.138, 0.603 if twist else 0.515, up)
    hip_y = lerp(-0.692 if dip else -0.532, -0.574, up)
    high = lerp(0.349 if dip else 0.555, 0.841 if twist else 0.613 if walk else 0.628, up)
    p = seat_to_table(rig, Vector((0, hip_y + y, z)), high, lerp(13, 22, up))
    lead = 1 if t < 0.5 else -1
    if twist:
        p.bend("spine", ry(-lead * 49 * up))
        p.bend("head", ry(-lead * 14 * up))
    for s in SIDES:
        foot = Vector((s * (0.225 if twist else 0.164), -0.984, 0.09)) + travel[-s]
        p.leg(s, foot, (s * 0.161, -0.306, 1), rz(s * 6))
        wrist = Vector((s * (0.312 if twist else 0.272), 0.061 if twist else 0, 0.032)) + travel[s]
        if twist and lead == s:
            target = p.head(f"arm{s}") + Vector((-0.396 * s, 0.393, 0.193))
            wrist = wrist.lerp(target, up) + Vector((s * 0.315, 0.169, 0.312)) * math.sin(up * math.pi)
            turn = rz(35 * s * (1 - up) + 42 * s * up) @ rx(4 - 148 * up)
            p.hold(s, None, turn @ -Y, turn @ -Z, (s * (0.281 + 0.389 * up), 1, 0.067 - 0.207 * up + 0.97 * math.sin(up * math.pi)),
                   wrist=wrist, forearm_roll=s * 46)
            # Unload the heel of the palm first, then straighten the
            # reaching hand in the same plane as its forearm.
            hand = p.delta[f"hand{s}"].to_quaternion()
            forearm = p.delta[f"forearm{s}"].to_quaternion()
            p.delta[f"hand{s}"] = hand.slerp(forearm, ease(up / 0.33)).to_matrix()
        else:
            palm(p, s, wrist, (s * 0.281, 1, 0.067), yaw=(35 if twist else 17) * s, forearm_roll=46 * s)
    return Frame(p, hands=SIDES)


add("reverse plank", long_line, mode="hold", frames=96, until=0.62, az=62, el=16)
add("reverse plank dips", long_line, mode="dip", az=68, el=15)
add("pilates leg pull back", long_line, mode="kick", frames=109, az=66, el=19)
add("reverse tabletop hold", table, mode="hold", frames=96, until=0.62, az=61, el=16)
add("reverse tabletop hip pulses", table, mode="pulse", frames=103, az=67, el=14)
add("crab dips", table, mode="dip", az=67, el=14)
add("crab crawl", table, mode="walk", frames=119, az=41, el=27)
add("thoracic bridge", table, mode="reach", frames=112, az=72, el=24)
