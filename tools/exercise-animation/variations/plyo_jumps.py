"""Plyometric jumps and hops on open floor: in place, over a line, for distance and loaded."""
import math

from mathutils import Vector
from pose import lerp

from .common import SIDES, X, Y, Z, rx, ry, rz
from .deadlifts import trap_bar
from .flight import (BACK, FORWARD, LAND, REACH, READY, REST, Act, cone, line, play, scripts)
from .squats import hold_load

script = scripts(__name__)
PAIR = {1: (0.11, 0), -1: (-0.11, 0)}
ONE = {1: (0.052, 0)}
QUIET = ((20, 80, 12), (-8, 88, 14), (8, 84, 13))


def shift(feet, x=0, y=0, z=0):
    return {s: (v[0] + x, v[1] + y, (v[2] if len(v) > 2 else 0) + z) for s, v in feet.items()}


def behind_head(f, act, t):
    """Hands clasped behind the head with the elbows wide."""
    p = f.pose
    turn = p.delta["head"]
    chest = p.delta["spine"]
    for s in SIDES:
        wrist = p.point("head", (s * 0.128, 0.062, 1.655))
        p.hold(s, None, turn @ Vector((-s, 0.5, 0.18)), turn @ -Y, chest @ Vector((s, -0.12, -0.1)),
               wrist=wrist, forearm_roll=s * 35)
    f.open_hands = SIDES


# In place

def bounce(single=False):
    feet = ONE if single else PAIR
    a = Act(feet, z=0.945, flat=13, arms=READY, lean=3)
    if single:
        a.swing(-1, 14, 62)
    for _ in range(4):
        a.jump(0.38 if single else 0.42, feet, flat=13, on=22, off=36, reach=0.816, lean=(3, 2, 3), arms=QUIET,
               mids={1: [(0.5, 3, 8, 0, 6)], **({} if single else {-1: [(0.5, 3, 8, 0, 6)]})})
        a.absorb(0.945, lean=3, arms=READY)
    return a.close()


def high(*, single=False, stick=False, mids=None, air=0.5, lean=(5, 6, 13), arms=(FORWARD, REACH, LAND),
         dip=0.75, low=0.7, free=(14, 82)):
    """Stand, dip, jump and settle again."""
    feet = ONE if single else PAIR
    a = Act(feet)
    if single:
        a.swing(-1, *free)
        dip, low, air = dip + 0.04, low + 0.05, air - 0.06
    a.to(0.15)
    a.to(0.38, dip, arms=BACK if arms else None)
    if single and arms:
        a.swing(-1, *free, at=0)
    a.jump(air, feet, lean=lean, arms=arms, mids=mids)
    a.mark("land")
    a.absorb(low, arms=(12, 30, 14) if arms else None)
    if stick:
        a.to(0.75)
    a.to(0.42, 0.906, arms=REST if arms else None)
    return a.close(0.2)


def rebound(count=2):
    a = Act(PAIR, z=0.73, arms=BACK)
    for _ in range(count):
        a.jump(0.52, PAIR, arms=(FORWARD, REACH, (-70, 24, 12)))
        a.absorb(0.73, arms=BACK, dt=0.16)
    return a.close()


def target(f, act, t):
    """A plate held out from a stand, level with the hands at the top of the jump."""
    if not hasattr(act, "top"):
        act.top = 0
        apex = play(f.pose.rig, (act.marks["land"] - act.air / 2) / act.length, act=act)
        act.top = apex.pose.point("hand1", apex.pose.grip(1) - Z * 0.05)
    top = act.top
    f.box((0, top.y, top.z + 0.022), (0.62, 0.19, 0.03), "band")
    f.tube((0.3, top.y, top.z + 0.022), (0.66, top.y, top.z + 0.022), 0.02, "steel")
    f.tube((0.66, top.y, 0), (0.66, top.y, top.z + 0.09), 0.026, "frame")
    f.box((0.66, top.y, 0.018), (0.34, 0.42, 0.036), "rubber")


def touching(single=False):
    a = high(single=single)
    a.air = 0.44 if single else 0.5
    return a


def split(loaded=False):
    feet = {1: (0.115, -0.345), -1: (-0.115, 0.455)}
    flat = {1: 0, -1: 38}
    a = Act(feet, z=0.56, hip=(0, 0.045), lean=9, flat=flat, arms=(30, 60, 10))
    for _ in range(2):
        a.jump(0.36 if loaded else 0.42, feet, leave=(0, 0.02), touch=(0, 0.02), flat=0, lean=(5, 4, 6),
               off=42, reach=0.8, arms=((-60, 60, 12), (-112, 50, 14), (-45, 60, 12)),
               mids={1: [(0.5, 27, 30, 0, 14)], -1: [(0.5, -20, 32, 0, 30)]})
        a.plants[-1][-1].flat = a.plants[-1][-1].on = 38
        a.absorb(0.56, hip=(0, 0.045), lean=9, arms=(30, 60, 10))
    return a.close()


def frog():
    feet = {1: (0.29, 0), -1: (-0.29, 0)}
    a = Act(feet, z=0.6, out=27, lean=22)
    a.to(0.3)
    for i in range(3):
        a.jump(0.3, shift(feet, y=-0.42 * (i + 1)), lean=(16, 15, 18), reach=0.72, extend=0.75, arms=None, off=30,
               mids={s: [(0.5, 34, 52, 16)] for s in SIDES})
        a.absorb(0.55, dt=0.2, lean=24)
    a.to(0.35, 0.6)
    return a.close()


def pop():
    shut = {1: (0.085, 0), -1: (-0.085, 0)}
    wide = {1: (0.33, 0), -1: (-0.33, 0)}
    a = Act(shut, z=0.87, out=16, arms=(-20, 105, 16), lean=6)
    for _ in range(2):
        a.jump(0.24, wide, leave=(0, -0.03), touch=(0, 0.05), reach=0.77, off=26, lean=(6, 8, 14),
               arms=((-24, 105, 16), (-28, 106, 17), (-32, 108, 18)), mids={s: [(0.5, 14, 27, 11)] for s in SIDES})
        a.absorb(0.54, lean=27, arms=(-42, 112, 20), dt=0.24)
        a.jump(0.27, shut, leave=(0, 0.02), touch=(0, -0.03), reach=0.8, off=26, lean=(12, 9, 6), dt=0.24,
               arms=((-32, 108, 18), (-28, 106, 17), (-24, 105, 16)), mids={s: [(0.5, 14, 27, 6)] for s in SIDES})
        a.absorb(0.87, lean=6, arms=(-20, 105, 16))
    return a.close()


def quarter():
    a = Act(PAIR)
    for yaw, home in ((90, 0), (0, 90)):
        land = {s: tuple((rz(yaw) @ Vector((*PAIR[s], 0))).xy) for s in SIDES}
        a.to(0.12)
        a.to(0.32, 0.74, arms=BACK)
        a.jump(0.45, land, yaw=yaw, arms=((-70, 40, 12), (-100, 40, 16), LAND))
        a.absorb(0.7, arms=(5, 40, 16))
        a.to(0.36, 0.906, arms=REST)
    return a.close(0.05)


def back_and_forth():
    a = Act(PAIR, z=0.75, arms=(24, 40, 12))
    for y in (0.46, 0):
        a.to(0.14)
        a.to(0.16, 0.72, arms=BACK)
        a.jump(0.34, shift(PAIR, y=y), lean=(16, 14, 20) if y else (12, 11, 14),
               arms=((-40, 40, 12), (-62, 40, 14), (-30, 40, 13)))
        a.absorb(0.7, arms=(30, 40, 12))
        a.to(0.26, 0.75, arms=(24, 40, 12))
    return a.close()


# Lines

def over_line(*, single=False, sideways=False):
    together = {1: (0.075, 0), -1: (-0.075, 0)}
    feet = {1: (0, 0)} if single else together
    if sideways:
        spots = [shift(feet, x=0.15 + 0.02 * (not single)), shift(feet, x=-0.15 - 0.02 * (not single))]
    else:
        spots = [shift(ONE if single else feet, y=0.17), shift(ONE if single else feet, y=-0.2)]
    a = Act(spots[0], z=0.87, flat=9, arms=READY, lean=10)
    if single:
        a.swing(-1, 16, 74)
    for _ in range(2):
        for spot in (spots[1], spots[0]):
            mid = [(0.5, 16, 34)]
            a.jump(0.25, spot, flat=9, on=18, off=30, reach=0.79, lean=(9, 9, 9), arms=QUIET, ahead=0.05,
                   behind=0.06, mids={1: mid} if single else {1: mid, -1: mid}, extend=0.818)
            a.absorb(0.87, lean=10, arms=READY)
    return a.close()


def floor_line(sideways):
    if sideways:
        return lambda f, act, t: line(f, (0, -0.62, 0), (0, 0.5, 0))
    return lambda f, act, t: line(f, (-0.6, -0.056, 0), (0.6, -0.056, 0))


# Distance

def forward(count, stride, *, stick=False, single=False):
    """Jump or hop down the floor, linking every landing to the next take-off."""
    feet = ONE if single else PAIR
    a = Act(feet, arms=REST)
    tucked = [(0.3, 0, 60), (0.62, 52, 78), (0.85, 40, 40)] if single else [(0.35, 4, 62), (0.72, 58, 62)]
    if single:
        a.swing(-1, 14, 76)
        a.swing(-1, 14, 82, at=0.2)
    a.to(0.2)
    a.to(0.42, 0.72 if single else 0.64, arms=BACK, lean=24 if single else 38)
    for i in range(count):
        if single:
            a.swing(-1, -12, 86)
        a.jump(0.36 if single else 0.46, shift(feet, y=-stride * (i + 1)), ahead=0.17,
               behind=0.12 if single else 0.2, lean=(22, 15, 15) if single else (26, 20, 20), reach=0.8,
               arms=((-60, 30, 12), (-105, 26, 12), (-50, 30, 13)) if single else
               ((-100, 14, 10), (-128, 12, 10), (-75, 20, 12)), mids={s: tucked for s in feet})
        if single:
            a.swing(-1, 42, 80, at=-0.28)
            a.swing(-1, 22, 70)
        last = i == count - 1
        if last:
            a.absorb(0.7 if single else 0.6, arms=(-35, 34, 16), lean=26 if single else 32)
            if single:
                a.swing(-1, 8, 92)
        else:
            a.absorb(0.76 if single else 0.68, arms=(42, 20, 12), lean=20 if single else 30, moving=True)
    if stick:
        a.to(0.75)
    else:
        a.to(0.45, 0.906, arms=REST)
        if single:
            a.swing(-1, 14, 76)
        a.to(0.15)
    return a.close()


def sideways_broad():
    feet = {1: (0.16, 0), -1: (-0.16, 0)}
    a = Act(shift(feet, x=-0.45), z=0.74, arms=(20, 44, 14))
    for x in (0.45, -0.45):
        a.to(0.12)
        way = 1 if x > 0 else -1
        a.to(0.26, 0.62, arms=BACK, roll=0)
        a.jump(0.42, shift(feet, x=x), ahead=0.17, behind=0.16, lean=(16, 13, 18),
               arms=((-60, 40, 16), (-92, 34, 22), (-44, 44, 20)))
        a.set("roll", way * 7, -0.42)
        a.set("roll", way * 3, -0.2)
        a.set("roll", -way * 4)
        a.absorb(0.6, arms=(-10, 50, 18), roll=0)
        a.to(0.3, 0.74, arms=(20, 44, 14))
    return a.close()


def hop_cone():
    a = Act({1: (0.25, 0)}, z=0.79, arms=(14, 60, 18), lean=14)
    a.swing(-1, -6, 78)
    for _ in range(2):
        for x in (-0.25, 0.25):
            a.jump(0.38, {1: (x, 0)}, ahead=0.1, behind=0.1, lean=(12, 13, 13), on=15,
                   arms=((-14, 66, 20), (-40, 62, 26), (-10, 62, 20)),
                   mids={1: [(0.5, 50, 92)]})
            a.absorb(0.78, dt=0.17, lean=15, arms=(14, 60, 18))
    return a.close()


# Loads

def carrying(f, act, t):
    for s in SIDES:
        f.pose.delta[f"scapula{s}"] = f.pose.delta["spine"].copy()
    hold_load(f, "pair")


def on_back(f, act, t):
    hold_load(f, "back")


def in_frame(f, act, t):
    """Long arms down to the raised handles beside the thighs."""
    p = f.pose
    from .deadlifts import straight_grip
    hips = act.hips(t)
    for s in SIDES:
        point = straight_grip(p, s, s * 0.332, hips.y - 0.045 - 0.05 * max(0, 0.9 - hips.z), -s * X)
        p.hold(s, point, -Z, -s * X, (s * 0.41, 1, 0))
    trap_bar(f)


def loaded(air, dip, low, lean=(6, 5, 13)):
    a = Act(PAIR)
    a.to(0.2)
    a.to(0.4, dip)
    a.jump(air, PAIR, arms=None, lean=lean)
    a.absorb(low)
    a.to(0.42, 0.906)
    return a.close(0.25)


script("pogo jump", bounce(), az=48, el=11)
script("single-leg pogo jump", bounce(True), side=1, az=48, el=11)
script("vertical jump", high(), az=50, el=11)
script("vertical jump and stick", high(stick=True, low=0.62), az=56, el=11)
script("repeated vertical jumps", rebound(), az=50, el=11)
script("jump and reach", touching(), decor=target, az=40, el=11)
script("single-leg jump and reach", touching(True), decor=target, side=1, az=40, el=11)
script("single-leg tuck jump", high(single=True, mids={1: [(0.26, 40, 62), (0.52, 112, 128), (0.8, 46, 60)]},
                                    free=(-4, 74), lean=(5, 12, 14), arms=(FORWARD, (-88, 34, 12), LAND)),
       side=1, az=56, el=12)
script("pike jump", high(mids={s: [(0.2, 26, 14, 0, 30), (0.5, 86, 3, 0, 32), (0.8, 30, 14)] for s in SIDES},
                         air=0.56, lean=(5, 27, 14), arms=((-110, 14, 9), (-66, 4, 4), LAND)), az=66, el=12)
script("split squat jump", split(), side=1, az=58, el=12)
script("double-leg butt kick jump", high(mids={s: [(0.24, 0, 58), (0.52, -7, 128), (0.8, 6, 52)] for s in SIDES},
                                         arms=((-50, 40, 12), (-72, 44, 14), (-40, 40, 13))), az=62, el=11)
script("single-leg butt kick jump", high(single=True, mids={1: [(0.24, 0, 58), (0.52, -7, 128), (0.8, 6, 52)]},
                                         free=(34, 66), arms=((-50, 40, 12), (-72, 44, 14), (-40, 40, 13))),
       side=1, az=62, el=11)
script("frog hops", frog(), upper=behind_head, loop=False, preview=0.62, az=52, el=15)
script("pop squat", pop(), az=28, el=13)
script("quarter-turn jump", quarter(), az=40, el=14)
script("backward and forward jump", back_and_forth(), az=66, el=14)
script("front-to-back line hop", over_line(), decor=floor_line(False), az=58, el=16)
script("lateral line hop", over_line(sideways=True), decor=floor_line(True), az=152, el=16)
script("single-leg front-to-back line hop", over_line(single=True), decor=floor_line(False), side=1, az=58, el=16)
script("single-leg lateral line hop", over_line(single=True, sideways=True), decor=floor_line(True),
       side=1, az=152, el=16)
script("broad jump and stick", forward(1, 1.2, stick=True), loop=False, az=62, el=13)
script("repeated broad jumps", forward(3, 0.82), loop=False, preview=0.95, az=62, el=14)
script("lateral broad jump", sideways_broad(), az=156, el=14)
script("single-leg hop", forward(3, 0.66, single=True), loop=False, preview=0.92, side=1, az=62, el=14)
script("single-leg hop and stick", forward(1, 0.72, stick=True, single=True), loop=False, side=1, az=60, el=13)
script("single-leg lateral hop", hop_cone(), decor=lambda f, act, t: cone(f, 0, -0.056), side=1, az=24, el=15)
script("dumbbell squat jump", loaded(0.4, 0.75, 0.7), upper=carrying, az=50, el=11)
script("barbell squat jump", loaded(0.36, 0.72, 0.68), upper=on_back, az=48, el=12)
script("trap bar jump", loaded(0.34, 0.7, 0.68, lean=(9, 6, 15)), upper=in_frame, az=50, el=17)
script("dumbbell split squat jump", split(True), upper=carrying, side=1, az=58, el=12)
