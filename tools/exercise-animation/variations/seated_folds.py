"""Seated forward folds, twists and the alternating Pilates saw."""
import math

from mathutils import Vector
from pose import ease, lerp, rep
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .mat import plant_shoulder, reach, seat, shoe, sole_height
from .standing_core import long_arm


def extend(p, s, spread=0, distance=0.828, width=0.101):
    """Knee and toes face up. The heel stays down while the pelvis tilts."""
    turn = rz(s * spread)
    foot = turn @ rx(-91)
    distance -= (width - 0.085) * math.sin(math.radians(spread))
    tip = X * (width * s) - turn @ Y * distance + Z * sole_height(foot)
    p.leg(s, tip, turn @ Vector((s * 0.052, -0.191, 1)), shoe(foot, s))


def straight(p, spread):
    for s in SIDES:
        extend(p, s, spread)


def one_leg(p):
    extend(p, 1, width=0.119)
    foot = ry(-90)
    p.leg(-1, (-0.076, -0.292, sole_height(foot)), (-1, -0.104, 0.089), shoe(foot, -1))


def forward(rig, t, *, single=False):
    d = stroke(t, True)
    pivot = ease((t - 0.022) / 0.265)
    if single:
        d = ease((t - 0.218) / 0.464)
    p = seat(rig, one_leg if single else lambda p: straight(p, 1),
             hinge=lerp(3, 53, d), curve=13 * d,
             twist=(-18 + 27 * pivot) if single else 0, nod=-6 * d)
    for s in SIDES:
        # Reach around the extended foot rather than pulling on it.
        start = Vector((0.183 * s, -0.264, 0.268))
        end = Vector(((0.119 + 0.139 * s) if single else 0.189 * s, -0.668, 0.205))
        wrist = start.lerp(end, d)
        wrist.z += 0.054 * math.sin(d * math.pi)
        inward = d if single else 0.55 * d
        direction = (-s * (0.201 + 0.66 * inward), -1 + 0.555 * inward, -0.322)
        reach(p, s, wrist, direction, (-s * 0.463, 0, -1),
              elbow=(s, 0.34, 0.36) if single else (s, 0.76, 0.341), roll=34)
    return Frame(p, hands=SIDES)


def straddle(rig, t):
    d = stroke(t, True)
    p = seat(rig, lambda p: straight(p, 48), hinge=11 + 47 * d, curve=5 * d, nod=-4)
    p.elevate(-9)
    for s in SIDES:
        # Walk each hand in two small steps, alternating which hand bears
        # weight, with the fingertips reaching the mat before the palms.
        x = s * 0.122
        advance, height = 0, 0
        for i in range(0 if s == 1 else 1, 4, 2):
            step = ease(4 * d - i)
            advance += step * (1 if i in (0, 3) else 2) / 3
            height += math.sin(step * math.pi) * 0.077
        angle = lerp(35, 4, ease(d / 0.648))
        axis = rx(angle)
        z = 0.032 + 0.177 * (math.sin(math.radians(angle)) - math.sin(math.radians(4)))
        wrist = Vector((x, -0.307 - 0.582 * advance, z + height))
        reach(p, s, wrist, axis @ -Y, axis @ -Z, elbow=(s * 0.531, 0.68, -0.462))
    return Frame(p, hands=SIDES)


def rotation_legs(p):
    extend(p, -1, width=0.112)
    p.leg(1, (-0.268, -0.383, 0.09), (-0.354, -0.276, 1), shoe(rz(8), 1))


def seated_turn(rig, t):
    lift = ease((t - 0.028) / 0.234)
    d = ease((t - 0.171) / 0.485)
    p = seat(rig, rotation_legs, hinge=-9, curve=11 - 7 * lift, twist=7 + 53 * d, nod=4 - 4 * lift)
    wrist = Vector((0.172, 0.228, 0.048))
    plant_shoulder(p, 1, wrist)
    reach(p, 1, wrist, (1, 0.35 - d * 0.636, -0.134), -Z, elbow=(-0.461, 1, 0.21))
    knee = p.head("shin1")
    wrist = knee + Vector((-0.157 + 0.103 * d, -0.145, 0.012 - 0.07 * d))
    reach(p, -1, wrist, (0.944, 0.248, 0.292 - 0.463 * d), Y, elbow=(-1, 0.31, -0.433))
    return Frame(p, hands=SIDES)


def pilates_forward(rig, t):
    d = stroke(t)
    chin = rep(t, 0.021, 0.218, 0.658, 0.951)
    p = seat(rig, lambda p: straight(p, 9), hinge=11 * d, curve=37 * d, nod=19 * chin)
    for s in SIDES:
        long_arm(p, s, (-s * 0.073, -1, -0.054 - d * 0.199), -Z, (s, 0.109, -0.751))
    return Frame(p, hands=SIDES)


def twist(rig, t, *, saw=False):
    v = (t % 0.5) * 2
    side = 1 if t < 0.5 else -1
    twist = rep(v, 0.041, 0.337 if saw else 0.432, 0.712 if saw else 0.539, 0.97)
    fold = rep(v, 0.228, 0.478, 0.563, 0.796) if saw else 0
    p = seat(rig, lambda p: straight(p, 22 if saw else 0),
             hinge=34 * fold, curve=23 * fold, twist=side * (57 * twist - 10 * fold),
             nod=17 * fold)
    p.bend("spine", rz(29 * side * fold))
    for s in SIDES:
        direction = p.delta["spine"] @ (X * s)
        if s == -side and fold:
            foot = p.head(f"foot{side}")
            target = foot + Vector((0.124 * side, -0.025, 0.149))
            sh = p.head(f"arm{s}")
            axis = (target - sh).normalized()
            wrist = sh + direction.lerp(axis, fold).normalized() * lerp(0.598, (target - sh).length, fold)
            wrist.z += 0.245 * math.sin(math.pi * fold) * (1 + fold)
            fingers = direction.lerp(Vector((side * 0.205, -1, -0.322)), fold)
            pole = s * Z.cross(direction) + (-0.219 + 2.17 * fold) * Z
            reach(p, s, wrist, fingers, -Z, elbow=pole, roll=40)
        else:
            long_arm(p, s, direction, -Z, s * Z.cross(direction) - 0.219 * Z)
    return Frame(p, hands=SIDES)


add("seated forward fold", forward, loop=False, az=108, el=23, frames=86)
add("head-to-knee pose", forward, single=True, loop=False, az=61, el=28, frames=93, side=1)
add("seated straddle stretch", straddle, loop=False, az=33, el=28, frames=105)
add("seated spinal twist", seated_turn, loop=False, az=27, el=30, frames=89)
add("pilates spine stretch forward", pilates_forward, az=117, el=20, frames=89)
add("pilates spine twist", twist, az=5, el=34, frames=119)
add("pilates saw", twist, saw=True, az=9, el=37, frames=152)
