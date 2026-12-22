"""Foot loops, one-handed leg guides and a low hip-crease anchor."""
import math

from mathutils import Vector
from pose import ease, lerp
from . import add
from .common import Frame, SIDES, X, Z, rx, rz, straight_wrist, stroke
from .leg_core import back, long_leg
from .mat import reach, seat, shoe, sole_height
from .scene import Pin
from .seated_folds import extend


def arch(f, hands=SIDES, *, ball=False):
    """Follow the sole under the ball or arch, with the long spans
    anchored in the fists. All short segments are rigid in shoe space."""
    p = f.pose
    turn = p.delta["foot1"] @ rz(9.17)
    y = -0.132 if ball else -0.087

    def anchor(x, z):
        return Pin(p.head("foot1") + turn @ Vector((x, y, z)), "foot1")

    f.tube(anchor(-0.056, -0.095), anchor(0.056, -0.095), 0.012, "band")
    for s in SIDES:
        outer = anchor(s * 0.066, -0.014)
        f.tube(anchor(s * 0.056, -0.095), outer, 0.011, "band")
        f.tube(outer, f.handle(s if len(hands) == 2 else hands[0]), 0.01, "band")


def calf(rig, t):
    d = stroke(t, True)

    def legs(p):
        extend(p, -1, width=0.151)
        turn = rx(-69 - 32 * d)
        ankle = Vector((0.144, -0.822, sole_height(turn)))
        p.leg(1, ankle, (0.061, -0.173, 1), shoe(turn, 1))

    p = seat(rig, legs, hinge=17 - 14 * d, nod=14)
    f = Frame(p)
    for s in SIDES:
        grip = Vector((0.096 + s * 0.165, -0.581 + 0.195 * d, 0.363 + 0.06 * d))
        straight_wrist(p, s, grip, (s * 0.877, 0.91, -0.537), -s * X)
    arch(f, ball=True)
    return f


def guide(rig, t, *, mode):
    both = mode == "hamstrings"
    outside = mode == "adductors"
    d = stroke(t, True)
    hands = SIDES if both else (1,) if outside else (-1,)
    p = back(rig)
    extend(p, -1, width=0.142)
    tilt = lerp(26, 99, d) if both else 84
    roll = 0 if both else (61 if outside else -42) * d
    long_leg(p, 1, tilt, roll=roll, point=1, bend=4)
    f = Frame(p, hands=[s for s in SIDES if s not in hands])
    for s in SIDES:
        if s in hands:
            foot = p.head("foot1")
            sh = p.head(f"arm{s}")
            grip = sh.lerp(foot, 0.438)
            grip += Vector((s * (0.094 if both else 0.065), 0.018, 0.027))
            straight_wrist(p, s, grip, (s, 0.316, -0.706 if outside else -1), -s * X)
        else:
            reach(p, s, (0.643 * s, 0.145, 0.054), (s, -1, -0.048), Z,
                  elbow=(s * 0.59, 1, 0.07), roll=-42)
    arch(f, hands)
    return f


def figure_four(rig, t):
    cross = ease((t - 0.042) / 0.316)
    pull = ease((t - 0.361) / 0.302)
    p = back(rig)
    p.leg(-1, (-0.129, -0.409, 0.09), (-0.06, -0.476, 1), shoe(rz(-3), -1))
    for bone, goal in (("thigh-1", -207), ("shin-1", -73), ("foot-1", -55)):
        a = p.delta[bone].to_quaternion()
        end = rx(goal) @ (rz(9.17) if bone == "foot-1" else rz(0))
        p.delta[bone] = a.slerp(end.to_quaternion(), pull).to_matrix()
    hip = p.head("thigh-1")
    knee = p.head("shin-1")
    normal = X.cross(knee - hip).normalized()
    target = hip.lerp(knee, 0.783) - normal * 0.142 - X * 0.104
    tip = Vector((0.154, -0.398, 0.09)).lerp(target, cross)
    tip.z += (0.212 + 0.121 * cross) * math.sin(cross * math.pi)
    tip.x += 0.051 * math.sin(cross * math.pi)
    tip.y -= 0.085 * math.sin(cross * math.pi)
    pole = Vector((0.168, -0.39, 1)).lerp(Vector((1, -0.177, 0.326)), cross)
    p.leg(1, tip, pole)
    turn = rz(0).to_quaternion().slerp(p.delta["shin1"].to_quaternion(), ease(cross / 0.547))
    p.delta["foot1"] = shoe(turn.to_matrix(), 1)
    f = Frame(p, hands=SIDES)
    for s in SIDES:
        wrist = Vector((s * 0.325, 0.014, 0.054))
        reach(p, s, wrist, (s * 0.05, -1, -0.078), -Z, elbow=(s, 0.112, 0.026))
    # The low anchor stays put. The loop travels with the proximal thigh.
    post = Vector((0.292, -1.056, 0.159))
    f.rail(post.x, post.y, 0.443, 0.472)
    center = p.head("thigh1").lerp(p.head("shin1"), 0.228)
    axis = (p.head("shin1") - p.head("thigh1")).normalized()
    far = center - post
    lateral = far.cross(axis).normalized()
    away = axis.cross(lateral)
    points = []
    for i in range(7):
        a = i * math.pi / 6
        points.append(center + 0.114 * (math.cos(a) * lateral + math.sin(a) * away))
    f.cord(points, 0.017, "band")
    for s in SIDES:
        f.tube(post + s * X * 0.025, points[0 if s > 0 else -1], 0.016, "band")
    return f


add("banded calf stretch", calf, side=1, loop=False, az=109, el=22, frames=74)
add("banded hamstring stretch", guide, mode="hamstrings", side=1, loop=False, az=121, el=21, frames=87)
add("banded adductor stretch", guide, mode="adductors", side=1, loop=False, az=155, el=35, frames=85)
add("banded it-band stretch", guide, mode="hip", side=1, loop=False, az=156, el=33, frames=87)
add("banded figure-4 stretch", figure_four, side=1, loop=False, az=26, el=40, frames=108)
