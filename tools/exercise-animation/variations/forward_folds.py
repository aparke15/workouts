"""Standing hip hinges, fingertip landings and the reach into standing split."""
import math
from mathutils import Vector
from pose import Pose, ease, lerp
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .tabletop import palm


def floor_reach(p, s, *, spread=0.05, ahead=0.063):
    sh = p.head(f"arm{s}")
    # Land on the fingertips first, then roll through the palm as the
    # shoulder continues to descend. Match the open hand's reach envelope.
    a = ease((0.827 - sh.z) / 0.226)
    axis = rx(-90 * a)
    wrist = sh + Vector((s * spread, -ahead, -0.587))
    wrist.z = max(wrist.z, 0.184 * math.cos(a * math.pi / 2) + 0.033 * math.sin(a * math.pi / 2))
    p.hold(s, None, axis @ -Z, axis @ Y, (s * 0.62, 1, 0.12), wrist=wrist, forearm_roll=s * 62)


def fold(rig, t, *, style="fold"):
    half = style == "lift"
    wide = style == "straddle"
    staggered = style == "pyramid"
    d = stroke(t, not half)
    if half:
        d = 1 - d
    p = Pose(rig)
    width = 0.543 if wide else 0.131
    span = 0.282 if staggered else 0
    y = 0.027 + (0.064 if staggered else 0.146) * d
    if half:
        y += 0.164 * (1 - d)
    hinge = lerp(78 if half else 3, 111 if wide else 106 if staggered else 115, d)
    tilt = 14 * d if staggered else 22 * d
    p.turn(rx(hinge))
    p.bend("spine", rx(tilt))
    p.bend("head", rx(lerp(-13 if half else 0, 17, d)))
    height = 0.09 + math.sqrt(0.82 ** 2 - (width - 0.085) ** 2 - (y + span) ** 2)
    p.hips((0, y, height))
    for s in SIDES:
        pole = (s * 0.257, -1, 0)
        toe = -29 if staggered and s < 0 else -s * 9
        p.leg(s, (s * width, -s * span, 0.09), pole, rz(toe))
        floor_reach(p, s, spread=0.042 if not wide else -0.077)
        if half:
            glide = ease((0.565 - d) / 0.495)
            if glide:
                knee = p.head(f"shin{s}")
                wrist = p.head(f"hand{s}").lerp(knee + Vector((0.011 * s, -0.096, 0.083)), glide)
                direction = p.delta[f"hand{s}"] @ -Z
                palm_in = p.delta[f"hand{s}"] @ -Y
                p.hold(s, None, direction.lerp(Vector((0, 0.119, -1)), glide),
                       palm_in.lerp(Y, glide), (s * 0.62, 1, 0.12), wrist=wrist, forearm_roll=s * 62)
    return Frame(p, hands=SIDES)


def split(rig, t):
    d = stroke(t, True)
    p = Pose(rig)
    p.turn(rx(104 + 19 * d))
    p.bend("spine", rx(17 + 7 * d))
    p.bend("head", rx(21))
    p.hips((-0.062, 0.157 - 0.119 * d, 0.887 + 0.015 * d))
    p.leg(-1, (-0.128, 0, 0.09), (-0.095, -1, 0), rz(9.17))
    p.delta["thigh1"] = rx(-10 + 145 * d) @ ry(-3)
    p.delta["shin1"] = rx(17 + 120 * d) @ ry(-3)
    p.delta["foot1"] = rx(161 * d ** 1.31) @ rz(-9.17)
    for s in SIDES:
        palm(p, s, (-0.062 + s * 0.243, -0.381, 0.032), (s * 0.661, 1, 0.03),
             yaw=6 * s, forearm_roll=55 * s)
    return Frame(p, hands=SIDES)


add("standing forward fold", fold, loop=False, az=115, el=11, frames=84)
add("standing forward fold to half lift", fold, style="lift", az=105, el=13, frames=93)
add("wide-legged forward fold", fold, style="straddle", loop=False, az=147, el=14, frames=87)
add("pyramid pose", fold, style="pyramid", loop=False, az=119, el=14, frames=81, side=1)
add("standing split", split, loop=False, az=65, el=11, frames=84)
