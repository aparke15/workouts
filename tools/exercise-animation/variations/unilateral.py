"""Supported and free one-leg squats, lateral weight transfer and step-ups."""
import math

from mathutils import Vector
from pose import Pose, ease, lerp, rep
from squats_pose import Foot, curve, trunk_lean

from . import add
from .common import Frame, SIDES, X, Y, Z, arm, band_loop, relaxed, rx, ry, rz, stroke
from .lunges import plant
from .squats import clasp, dome, hold_load, platform, reach, straps


def pistol(rig, t, *, style="reach", box=False, bottom=0.338):
    d = stroke(t)
    p = Pose(rig)
    f = Frame(p)
    lean = 31 if style in ("kb", "db") else 27 if style == "trx" else 40
    trunk_lean(p, 4 + d * (lean - 4))
    travel = 0.349 if box else 0.259 if style == "trx" else 0.218
    p.hips((0.069, 0.004 + travel * d, lerp(0.908, bottom, d)))
    p.leg(1, (0.083, 0, 0.09), (0.032, -1, 0), rz(-5))
    angle = lerp(37 if box else 52, 78 if box else 86, d)
    turn = rx(-angle)
    p.leg(-1, p.head("thigh-1") + turn @ Vector((-0.059, 0, -0.826)), turn @ -Y, rx(9 - angle))
    if box:
        platform(f, 0.428, bottom - 0.117)
    if style == "trx":
        straps(f, length=1.151, reach_length=0.49 + 0.168 * d)
    else:
        hold_load(f, style, 0.91 + 0.09 * d)
    return f


def shrimp(rig, t):
    p = Pose(rig)
    f = Frame(p)
    d = stroke(t)
    trunk_lean(p, 5 + 21 * d)
    p.hips((0.065, 0.021 + 0.16 * d, lerp(0.904, 0.453, d)))
    p.leg(1, (0.092, 0, 0.09), (0.064, -1, 0), rz(-4))
    ankle = p.head("thigh-1") + Vector((-0.093, 0.236 - 0.063 * d, 0.019))
    p.leg(-1, ankle, (0.094, -0.27, -1), rx(135))
    reach(p, 1, 74 + 16 * d, -0.12)
    p.hold(-1, ankle + Vector((-0.037, -0.041, 0.038)), (0, 0.8, -1), X, (-1, 0.8, -0.3))
    return f


def sissy(rig, t):
    p = Pose(rig)
    f = Frame(p)
    d = stroke(t)
    trunk_lean(p, -4 - 40 * d, gaze=0.22)
    shoe = Foot(rig, 1, 0.128, 0)
    ankle, turn = shoe.place(0, 0, 16 + 32 * d)
    for s in SIDES:
        p.delta[f"shin{s}"] = rx(8 + 48 * d)
        p.delta[f"foot{s}"] = rx(16 + 32 * d)
    p.place("foot1", p.rest("foot1"), ankle)
    f.rail(-0.531, 0.045, 1.283)
    p.hold(-1, (-0.531, 0.045, 1.16 - 0.155 * d), (-1, -0.7, 0), -Y, (-1, 0.85, -0.45))
    reach(p, 1, 44 + 24 * d)
    return f


def lateral(rig, t, *, cossack=False):
    p = Pose(rig)
    f = Frame(p)
    u = min(t, 1 - t)
    d = stroke(t) if cossack else ease((u - 0.079) / 0.37)
    step = 1 if cossack else ease((u - 0.056) / 0.241)
    width = 0.524 if cossack else 0.464
    h = lerp(0.785 if cossack else 0.904, 0.373 if cossack else 0.5, d)
    back = 0.119 * d if cossack else 0.193 * d
    trunk_lean(p, 3 + (21 if cossack else 33) * d)
    # The extended heel stays grounded as the toes turn up for the Cossack.
    trail = rz(-16 - 55 * d) @ rx(-42 * d) if cossack else rz(8)
    ankle = Vector((-width, 0, 0.09))
    if cossack:
        heel = Vector((0.0129, 0.08, -0.09))
        ankle += rz(-16) @ heel - trail @ heel
    room = math.sqrt(max(0, 0.829 ** 2 - (h - ankle.z) ** 2 - (back - ankle.y) ** 2))
    travel = 0.085 + ankle.x + room
    x = travel * ease(d / 0.5) if cossack else lerp(-width + 0.11, travel, ease((u - 0.06) / 0.3))
    p.hips((x, back, h))
    lead = Vector((lerp(-width + 0.22, width, step), 0, 0.09 + 0.135 * math.sin(math.pi * step)))
    plant(p, {1: (lead, rz(27 if cossack else -5)), -1: (ankle, trail)},
          {1: (0.84 if cossack else 0.19, -1, 0), -1: (-0.51, -1, 0.52)})
    clasp(p)
    return f


def side_lift(rig, t):
    u = (2 * t) % 1
    leg = 1 if t < 0.5 else -1
    d = rep(u, 0.014, 0.204, 0.235, 0.462)
    out = rep(u, 0.486, 0.659, 0.716, 0.922)
    shift = rep(u, 0.348, 0.505, 0.886, 0.998)
    p = Pose(rig)
    f = Frame(p)
    trunk_lean(p, 4 + 28 * d)
    p.hips((-leg * 0.139 * shift, 0.222 * d, 0.903 - 0.427 * d))
    for s in SIDES:
        if s == leg:
            ankle = Vector((s * (0.184 + 0.508 * out), 0, 0.09 + 0.466 * out))
            hip = p.head(f"thigh{s}")
            ankle.z = max(ankle.z, hip.z - math.sqrt(0.829 ** 2 - (hip - ankle).xy.length_squared))
            p.leg(s, ankle, (s * 0.23, -1, 0), ry(-s * 46 * out) @ rz(s * 9))
        else:
            p.leg(s, (s * 0.184, 0, 0.09), (s * 0.26, -1, 0), rz(s * 9))
    clasp(p)
    band_loop(f)
    return f


for key, style, bottom in [
    ("single leg squat", "reach", 0.436),
    ("single-leg box squat", "reach", 0.531),
    ("pistol squat", "reach", 0.332),
    ("dumbbell pistol squat", "db", 0.346),
    ("kettlebell pistol squat", "kb", 0.342),
    ("trx pistol squat", "trx", 0.321),
]:
    add(key, pistol, style=style, box="box" in key, bottom=bottom, side=1, frames=81, az=55, el=15)
add("shrimp squat", shrimp, side=1, az=64, el=13, frames=78)
add("sissy squat", sissy, az=62, el=14)
add("cossack squat", lateral, cossack=True, side=1, az=29, el=15)
add("side lunge", lateral, side=1, az=27, el=14, frames=66)
add("squat to lateral leg lift", side_lift, az=31, el=18, frames=112)
