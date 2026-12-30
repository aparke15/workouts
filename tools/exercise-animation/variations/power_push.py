"""Takeoffs, soft catches and moving support points for dynamic push-ups."""
import math

from mathutils import Vector
from squats_pose import hermite
from pose import ease, lerp, rep

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz
from .tabletop import palm
from .pushups import plank, support_at


def spring(rig, t, *, clap=False):
    width = 0.303
    top, y = support_at(rig, width, reach=0.589 if clap else 0.591)
    launch, land = (17.7 / 42, 26.3 / 42) if clap else (0.445, 0.611)
    duration = 2.1 if clap else 2
    span = land - launch
    # Between the planted phases the body pivots about the toes. The same
    # velocity is carried across takeoff and touchdown on the cubic segments.
    apex = 11.6 * (span * duration) ** 2 / 8
    speed = 4 * apex / span
    arc = meet = 0
    if t < 0.305:
        height = lerp(top, 0.221, ease((t - 0.022) / 0.283))
    elif t < launch:
        height = hermite((0.305, 0.221), (launch, top), 0, speed, t)
    elif t < land:
        u = (t - launch) / span
        arc = 4 * u * (1 - u)
        height = top + apex * arc
        meet = rep(u, 0.008, 0.434, 0.551, 0.992) if clap else 0
    elif t < 0.758:
        height = hermite((land, top), (0.758, 0.337), -speed, 0, t)
    else:
        height = lerp(0.337, top, ease((t - 0.758) / 0.223))
    p = plank(rig, height)
    for s in SIDES:
        turn = ry(90 * s * meet) @ rz(s * 4 * (1 - meet)) @ rx(4)
        wrist = Vector((s * lerp(width, 0.032, meet), y - meet * 0.14 + arc * 0.027,
                        0.032 + (apex + 0.063) * arc + 0.133 * meet))
        p.hold(s, None, turn @ -Y, turn @ -Z, (s * 0.79, 1, 0.26),
               wrist=wrist, forearm_roll=s * (67 - 8 * meet))
    return Frame(p, hands=SIDES)


def spider(rig, t):
    # One opposite-side repetition per half cycle. The knee travels around
    # the outside of the ribs and hovers alongside the loaded elbow.
    steps = {s: rep(t * 2 - (0 if s == 1 else 1), 0.02, 0.438, 0.563, 0.962) for s in SIDES}
    top, y = support_at(rig, 0.272, lean=0.059)
    p = plank(rig, lerp(top, 0.257, max(steps.values())))
    for s in SIDES:
        palm(p, s, (s * 0.272, y, 0.032), (s * 0.41, 1, 0.052), yaw=6 * s)
        d = steps[s]
        if d > 0:
            keys = [f"{bone}{s}" for bone in ("thigh", "shin", "foot")]
            start = [p.delta[key].to_quaternion() for key in keys]
            ankle = p.head(keys[0]) + Vector((0.547 * s, 0.187, 0.017))
            p.leg(s, ankle, (s * 0.94, -1, 0.144), rx(68) @ rz(s * 13))
            for key, q in zip(keys, start):
                p.delta[key] = q.slerp(p.delta[key].to_quaternion(), d).to_matrix()
            p.bend(keys[0], rx(19.5 * math.sin(math.pi * d)))
    return Frame(p, hands=SIDES)


def walk(rig, t):
    phase = min(t, 1 - t) * 2
    depth = rep(phase, 0.224, 0.493, 0.543, 0.796)
    step = {1: ease((phase - 0.01) / 0.207), -1: ease((phase - 0.798) / 0.192)}
    middle = (step[1] + step[-1] - 1) * 0.124
    width = 0.247 + (step[1] - step[-1]) * 0.124
    top, _ = support_at(rig, width, reach=0.592)
    p = plank(rig, lerp(top, 0.228, depth))
    p.root += Vector((middle, 0.032, 0))
    for s in SIDES:
        rise = math.sin(math.pi * step[s]) ** 2
        shift = (2 * step[s] - 1) * 0.124
        palm(p, s, (s * 0.247 + shift, -0.644, 0.032 + 0.063 * rise),
             (s * 0.698, 1, 0.19), yaw=s * 6)
        p.leg(s, (s * 0.106 + shift, 0.681, p.head("foot1").z + rise * 0.052),
              (s * 0.429, 0, -1), rx(78))
    return Frame(p, hands=SIDES)


add("plyo push-up", spring, frames=40, az=54, el=13)
add("clap push-ups", spring, clap=True, frames=42, az=32, el=14)
add("spiderman push-up", spider, az=52, el=23, frames=105)
add("push-up walk", walk, az=33, el=29, frames=114)
