"""Supine leg work. Separate pelvic tilt, heel hover and upper-body contact."""

import math
from mathutils import Vector

from core_pose import curl
from pose import lerp, rep
from pulls import grasp
from . import add
from .common import Frame, SIDES, X, Y, Z, arm, rx, ry, rz, stroke
from .tabletop import palm


def back(rig, tilt=6, roll=0, floor=0):
    """Anchor the rib cage while the pelvis rolls under the shoulders."""
    p = curl(rig, tilt, 0, -6)
    p.place("spine", p.rest("spine"), (0, 0.107, floor + 0.131))
    if roll:
        p.turn(ry(roll), p.head("spine"))
        p.bend("spine", ry(-roll))
    return p


def sides(p, wide=False):
    for s in SIDES:
        shoulder = p.head(f"arm{s}")
        span = 0.59
        if wide:
            target = (s * (shoulder.x * s + span), shoulder.y - 0.008, 0.0333)
            palm(p, s, target, (0, -0.97, -0.15), yaw=s * 90)
        else:
            target = (s * 0.258, shoulder.y - span, 0.0333)
            palm(p, s, target, (s, 0, -0.22), yaw=s * 2)


def long_leg(p, s, lift, *, spread=0, roll=0, bend=2, point=30):
    facing = ry(roll) @ rz(s * spread)
    angle = -90 - lift - bend * 0.5
    p.delta[f"thigh{s}"] = facing @ rx(angle) @ ry(s * 3)
    p.delta[f"shin{s}"] = facing @ rx(angle + bend) @ ry(s * 3)
    p.delta[f"foot{s}"] = facing @ rx(angle + bend + point) @ rz(-s * 9)


def edge_grip(p):
    for s in SIDES:
        grasp(p, s, (s * 0.151, 0.86, 0.41), rz(-s * 90), (s * 0.78, 1, 1.28))


def legs(rig, t, *, mode):
    bench = mode == "bench"
    wide = mode == "wipers"
    wave = math.sin(math.tau * t)
    a = stroke(t)
    tilt = 6 + 46 * a if mode == "reverse" else 6
    if wide:
        # Roll the contact across the sacrum without lifting either shoulder.
        tilt += 18.4 * (math.sqrt(wave ** 2 + 0.0025) - 0.05)
    p = back(rig, tilt, 28 * wave if wide else 0, 0.44 if bench else 0)
    f = Frame(p, hands=() if bench else SIDES)
    if bench:
        f.bench((0, 0.351, 0))
        edge_grip(p)
    else:
        sides(p, wide)
    for s in SIDES:
        if mode == "reverse":
            p.delta[f"thigh{s}"] = rx(-180 - 43 * a) @ ry(s * 2)
            p.delta[f"shin{s}"] = rx(-90 - 43 * a) @ ry(s * 2)
            p.delta[f"foot{s}"] = rx(-65 - 43 * a) @ rz(-s * 8)
        elif mode == "flutter":
            long_leg(p, s, 8 + 8 * s * math.sin(2 * math.tau * t), point=39)
        elif mode == "scissor":
            long_leg(p, s, 15.5 + 15 * s * wave, spread=2 + 18 * math.cos(2 * math.tau * t))
        elif mode == "hover":
            lift = rep(t, 0.056, 0.281, 0.698, 0.951)
            long_leg(p, s, lerp(-2, 7.99, lift), point=23)
        elif wide:
            long_leg(p, s, 90, roll=64 * wave, point=21)
        else:
            long_leg(p, s, lerp(-1, 90, a), point=22 if bench else 33)
    return f


def hollow(rig, t):
    d = rep(t, 0.056, 0.311, 0.687, 0.956)
    p = curl(rig, 3 + 3 * d, 19 * d, -6 + 24 * d)
    p.hips((0, 0, 0.58))
    f = Frame(p, hands=SIDES)
    f.bench((0, 0.291, 0))
    for s in SIDES:
        long_leg(p, s, 1 + 13 * d, point=38)
        arm(p, s, rx(89 + 15 * d) @ ry(5 * s), rx(86 + 16 * d) @ ry(5 * s))
    return f


def dead_bug(rig, t):
    p = back(rig)
    a = rep((t * 2) % 1, 0.033, 0.319, 0.66, 0.968)
    for s in SIDES:
        move = a if (s == 1) == (t < 0.5) else 0
        leg = a - move
        arm(p, s, rx(180 - 78 * move), rx(178 - 78 * move))
        p.delta[f"thigh{s}"] = rx(-180 + 77 * leg)
        p.delta[f"shin{s}"] = rx(-90 - 9 * leg)
        p.delta[f"foot{s}"] = rx(-68 - 8 * leg) @ rz(-s * 7)
    return Frame(p, hands=SIDES)


add("lying leg raise", legs, mode="floor", az=66, el=22)
add("leg raise", legs, mode="bench", az=62, el=20, variant="flat bench")
add("flutter kicks", legs, mode="flutter", az=45, el=27, frames=68)
add("scissor kicks", legs, mode="scissor", az=26, el=34, frames=84)
add("six inch hold", legs, mode="hover", az=68, el=18, frames=91, until=0.6)
add("reverse crunches", legs, mode="reverse", az=58, el=22)
add("supine windshield wipers", legs, mode="wipers", az=29, el=28, frames=111)
add("bench hollow hold", hollow, az=63, el=20, frames=96, until=0.62)
add("dead bug hold", dead_bug, frames=128, until=0.33, dwell=8, az=54, el=23)
