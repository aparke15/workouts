"""Opening the hips, crossing the shins and bringing the arms behind the back."""
import math

from mathutils import Vector
from core_pose import settle
from grips import arm_arc
from pose import ease, lerp, rep
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .leg_core import back
from .mat import reach, seat, shoe, sole_height


def open_hips(p, spread, level):
    for s in SIDES:
        # Turn the shoes about their inside edges. Separate the ankles
        # enough to clear the opposite shoe until the soles meet.
        angle = math.radians(84 * level)
        turn = ry(s * 90 * spread)
        x = lerp(0.144, 0.09, spread) + 0.014 * math.sin(spread * math.pi)
        tip = Vector((s * x, -0.412 + 0.08 * spread, sole_height(turn)))
        pole = Vector((s * math.sin(angle), -0.11, math.cos(angle)))
        p.leg(s, tip, pole, shoe(turn, s))


def butterfly(rig, t, *, flat=False):
    if flat:
        turn = rep(t, 0.036, 0.258, 0.741, 0.962)
        spread = rep(t, 0.067, 0.382, 0.624, 0.916)
        p = back(rig)
        open_hips(p, turn, spread)
        settle(p, ("pelvis", "thigh1", "thigh-1", "spine", "head"), sink=0.0003)
        open_hips(p, turn, spread)
        for s in SIDES:
            wrist = (0.669 * s, 0.166, 0.053)
            reach(p, s, wrist, (s * 0.803, -1, -0.051), Z,
                  elbow=(s * 0.59, 1, 0.058), roll=-42)
    else:
        d = stroke(t, True)
        p = seat(rig, lambda p: open_hips(p, 1, 0.694 + 0.306 * d),
                 hinge=5 + 31 * d, curve=3, nod=-3)
        for s in SIDES:
            wrist = p.head(f"foot{s}") + Vector((s * 0.047, 0.097, 0.126))
            reach(p, s, wrist, (-s * 0.232, -1, -0.535), -Z,
                  elbow=(s, 0.237, 0.026))
    return Frame(p, hands=SIDES)


def crossed(p):
    for s in SIDES:
        turn = rz(-71 if s == 1 else 53) @ ry(s * 88)
        point = Vector((-0.052 if s == 1 else 0.045, -0.386 - s * 0.094, sole_height(turn)))
        p.leg(s, point, (s, -0.61, 0.594 if s == 1 else 0.511), shoe(turn, s))


def easy(rig, t):
    d = stroke(t, True)
    p = seat(rig, crossed, hinge=7 - 7 * d, curve=11 - 11 * d, nod=9 - 9 * d)
    p.elevate(4 - 9 * d)
    for s in SIDES:
        knee = p.head(f"shin{s}")
        wrist = knee + Vector((-s * 0.078, 0.069, 0.094 + 0.137 * (1 - d)))
        reach(p, s, wrist, (s * 0.61, -1, -0.109), -Z,
              elbow=(s * 0.716, 1, -0.31))
    return Frame(p, hands=SIDES)


def stacked(p):
    for s in SIDES:
        turn = rz(-s * 134) @ ry(s * 87)
        tip = Vector((-s * 0.279, -0.069 - s * 0.016, sole_height(turn)))
        p.leg(s, tip, (s * 0.148, -1, 0.269 + s * 0.223), shoe(turn, s))


def cow(rig, t):
    raise_arm = ease((t - 0.041) / 0.311)
    bend = ease((t - 0.295) / 0.241)
    wrap = ease((t - 0.352) / 0.333)
    p = seat(rig, stacked)
    p.delta["scapula1"] = ry(-13 * raise_arm)
    # Reach past the ear before bending the elbow behind the crown.
    upper = rx(-11 - 169 * raise_arm - 6 * bend) @ ry(-14 + 20 * raise_arm + 7 * bend)
    lower = rx(-35 - 154 * raise_arm - 142 * bend) @ ry(-9 + 24 * raise_arm + 12 * bend)
    arm_arc(p, 1, upper @ rz(-36 * raise_arm), lower, lower @ rx(-17 * bend) @ rz(-78 + 62 * bend), 78 - 62 * bend)
    # Bring the lower hand around the outside of the hip before it comes
    # up behind the waist to meet the descending fingers.
    sweep = ease(wrap / 0.557)
    up = ease((wrap - 0.267) / 0.733)
    wrist = Vector((-0.302, -0.193 + 0.423 * sweep, 0.183 + 0.122 * sweep))
    wrist.x -= 0.131 * math.sin(sweep * math.pi)
    wrist = wrist.lerp(Vector((-0.051, 0.155, 0.502)), up)
    turn = ry(-11 - 150 * up)
    direction = turn @ Vector((0, -0.271 * (1 - sweep), -1))
    palm = (turn @ X).lerp(-Y, up)
    reach(p, -1, wrist, direction, palm, elbow=(-0.625, 0.671, -0.843), roll=-21)
    return Frame(p, hands=SIDES)


add("butterfly stretch", butterfly, loop=False, frames=79, az=34, el=29)
add("reclined butterfly", butterfly, flat=True, frames=100, until=0.62, az=38, el=38)
add("easy pose", easy, loop=False, frames=75, az=43, el=25)
add("cow face pose", cow, loop=False, frames=103, az=145, el=19, side=1)
