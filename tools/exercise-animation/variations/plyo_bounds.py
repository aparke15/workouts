"""Leg-to-leg bounds, the skips, carioca and the wall sprint drill."""
import math

from mathutils import Vector

from .common import SIDES, X, Y, Z, rx
from .flight import REST, Act, cone, scripts

script = scripts(__name__)


def opposite(front, swing=52, bend=74, spread=14):
    """Arm `front` forward and the other one back."""
    return {front: (-swing, bend, spread), -front: (swing * 0.8, bend, spread)}


# Bounds

def sideways(stick=False):
    """Push off the outside leg, land on the other and either rebound or freeze."""
    low = 0.7
    a = Act({1: (0.42, 0)}, z=low, arms=opposite(-1), lean=26)
    a.swing(-1, -14, 74, -10)
    for s in (1, -1):
        if stick:
            a.to(0.55)
            a.swing(-s, -14, 74, -10)
            a.to(0.24, low - 0.05, lean=30)
        a.set("roll", -s * 9, 0.1)
        a.jump(0.4, {-s: (-s * 0.42, 0)}, ahead=0.24, behind=0.13, lean=(20, 15, 21), on=12,
               arms=(opposite(-s, 20), opposite(s, 10), opposite(s, 40)),
               mids={s: [(0.35, -4, 34, 14), (0.8, -8, 66, 4)], -s: [(0.4, 22, 44, 20)]})
        a.absorb(low, lean=26, arms=opposite(s), roll=0)
        a.swing(s, -14, 74, -10)
    return a.close()


def travel(count, spots, *, air, slope=None, knee=(66, 88), lean=(12, 9, 11), low=0.78, first=1, flat=0,
           trail=((0.3, -22, 40), (0.85, -12, 82))):
    """Bounds in one direction, starting and finishing balanced on one foot."""
    s = first
    a = Act({s: spots[0]}, z=0.88, arms=opposite(-s, 30), flat=flat, lean=8)
    a.slope = slope
    a.swing(-s, 10, 76)
    a.to(0.12)
    a.to(0.26, low, lean=16, arms=opposite(-s, 40))
    a.swing(-s, 4, 88)
    for i in range(count):
        last = i == count - 1
        a.jump(air, {-s: spots[i + 1]}, ahead=0.2, behind=0.13, lean=lean, on=max(flat, 6), flat=flat, off=42,
               arms=(opposite(-s, 14), opposite(s, 40), opposite(s, 48)),
               mids={s: trail,
                     -s: [(0.12, knee[0] * 0.7, knee[1] + 8), (0.42, *knee), (0.8, 34, 44)]})
        s = -s
        if last:
            a.absorb(0.76, dt=0.2, lean=16, arms=opposite(-s, 30))
            a.swing(-s, 6, 90)
            a.to(0.35, 0.88, lean=6, arms=opposite(-s, 16))
            a.swing(-s, 20, 72)
            a.to(0.12)
        else:
            a.absorb(low, dt=0.11, lean=14, moving=True)
            a.swing(-s, 6, 98)
    return a.close()


ZIGZAG = [(s * 0.3, -0.62 * i) for i, s in enumerate((1, -1, 1, -1, 1))]
RISE = math.tan(math.radians(11))
START = 0.42


def hill_height(y):
    return max(0, (START - y) * RISE)


def climb():
    # The shoe pivots at its front edge, so that is the point set on the slope.
    spots = [(s * 0.07, -0.66 * i, hill_height(-0.66 * i - 0.196)) for i, s in enumerate((1, -1, 1, -1, 1))]
    return travel(4, spots, air=0.36, slope=hill_height, lean=(17, 14, 17), knee=(74, 96), flat=-11, low=0.76)


def hill(f, act, t):
    top, end = START, -3.05
    slope = math.atan(RISE)
    length = (top - end) / math.cos(slope)
    middle = Vector((0, (top + end) / 2, hill_height((top + end) / 2))) - Vector((0, math.sin(slope), math.cos(slope))) * 0.02
    f.box(middle, (0.9, length, 0.04), "guide", rx(-math.degrees(slope)))
    for y in (-1.1, -2.2, -3.0):
        height = hill_height(y) - 0.045
        f.box((0, y, height / 2), (0.86, 0.05, height), "frame")


# Skips

def skip(count, *, hop, step, air, knee=(84, 98), both=False, low=0.8, high=0.87, beat=0.12, lean=8, loop=False,
         swing=52, pull=(6, 78)):
    """Take off and land on one foot with the other knee up, then step onto that other foot.

    `hop` and `step` are the distances covered by each part, negative backward.
    """
    s = 1
    y = 0
    up = (-158, 24, 10)

    def arms(front, amount=1):
        return ((44, 24, 10) if amount < 0.5 else up) if both else opposite(front, swing * amount)
    a = Act({s: (s * 0.075, y)}, z=low if loop else 0.9, arms=opposite(-s, swing) if loop and not both else REST)
    a.swing(-s, 2, 84)
    if not loop:
        a.to(0.12)
        a.to(0.24, low, lean=lean + 6, arms=(46, 24, 10) if both else opposite(-s, swing * 0.7))
        a.swing(-s, -2, 88)
    for i in range(count):
        last = i == count - 1 and not loop
        a.jump(air, {s: (s * 0.075, y - hop)}, ahead=0.05 + 0.24 * abs(hop) if hop >= 0 else 0.09,
               behind=0.02 + 0.16 * abs(hop), off=40 if low < 0.84 else 28, on=20, lean=(lean, lean - 2, lean),
               arms=((-90, 26, 10), up, (-120, 28, 10)) if both else
               (opposite(-s, swing * 0.6), opposite(s, swing * 0.8), opposite(s, swing)),
               mids={s: [(0.5, -4, 14)], -s: [(0.2, knee[0] * 0.66, knee[1]), (0.52, *knee), (0.95, knee[0] * 0.8, knee[1] * 0.85)]})
        y -= hop
        a.absorb(high, dt=0.07, moving=True, lean=lean)
        spot = (-s * 0.075, y - step)
        if last:
            spot = (-s * 0.1, y - step)
        a.to(beat, high - 0.015, hip=((a.knots[-1][3].x) * 0.4, y - step * 0.55 - 0.02), moving=True, lean=lean)
        a.plant(-s, spot, on=6)
        if last:
            a.lift(s, 30)
            a.swing(s, 8, 46, at=0.12)
            a.t += 0.26
            a.plant(s, (s * 0.1, y - step), on=4)
            a.to(0.02, 0.88, lean=5, moving=True)
            a.to(0.3, 0.906, arms=REST)
            a.to(0.12)
            break
        a.set(f"swing{s}", a.value(f"swing{s}", a.t), 0)
        a.to(0.05, low + 0.025, hip=(0, y - step * 0.8 - 0.01), moving=True, lean=lean + 2)
        a.lift(s, 34)
        s, y = -s, y - step
        a.swing(-s, *pull, at=0.08)
        a.to(0.09, low, moving=not loop, lean=lean + 3, arms=(46, 24, 10) if both else opposite(-s, swing))
    return a.close()


def side_skip():
    """Push off the trailing leg with the leading knee up, step out, and bring the feet together."""
    a = Act({-1: (-0.1, 0), 1: (0.1, 0)}, arms=REST)
    x = 0
    a.to(0.15)
    for i in range(3):
        a.to(0.24 if i == 0 else 0.1, 0.81, arms=(34, 40, 14), hip=(x - 0.03, 0.05), moving=i > 0, lean=12)
        a.lift(1, 30)
        a.jump(0.34, {-1: (x + 0.16, 0)}, ahead=0.17, behind=0.0, off=42, on=18, lean=(7, 5, 8),
               arms=((-40, 46, 16), (-96, 40, 24), (-50, 46, 18)),
               mids={-1: [(0.5, 0, 18, 4)], 1: [(0.12, 52, 86, 8), (0.5, 78, 94, 10), (0.95, 50, 62, 12)]})
        a.absorb(0.86, dt=0.09, moving=True, lean=9, hip=(x + 0.27, 0.01))
        a.to(0.09, 0.85, hip=(x + 0.42, 0.01), moving=True)
        a.plant(1, (x + 0.72, 0), on=8)
        a.to(0.06, 0.84, hip=(x + 0.53, 0.02), moving=True, arms=(0, 42, 14))
        a.lift(-1, 32)
        a.swing(-1, 14, 40, at=0.09)
        a.to(0.17, 0.85, hip=(x + 0.64, 0.03), moving=True)
        a.plant(-1, (x + 0.52, 0), on=8)
        x += 0.62
    a.to(0.3, 0.906, arms=REST)
    a.to(0.12)
    return a.close()


# Footwork

def grapevine():
    """Out leading with one side and back leading with the other, crossing in front and then behind."""
    start = -0.62
    a = Act({1: (start + 0.1, 0), -1: (start - 0.1, 0)}, z=0.85, arms=(-24, 40, 62), lean=8)
    beat = 0.23
    for lead in (1, -1):
        origin = lead * start
        plan = [(lead, 0.44, 0, 0), (-lead, 0.62, -0.17, 1), (lead, 0.9, 0, 0), (-lead, 1.06, 0.2, -1),
                (lead, 1.34, 0, 0), (-lead, 1.14, 0, 0)]
        for k, (foot, along, y, cross) in enumerate(plan):
            a.lift(foot, 34)
            knee = (44, 70) if cross == 1 else (6, 72) if cross == -1 else (26, 52)
            a.swing(foot, *knee, at=beat * 0.45)
            other = a.down[-foot].spot.x
            target = origin + lead * along
            x = (other + target) / 2
            turn = lead * cross * 34
            a.set("yaw", turn, beat * 0.9)
            a.set("twist", -turn, beat * 0.9)
            a.yaw = turn
            a.to(beat, 0.85 - 0.03 * abs(cross), hip=(x, 0.03), moving=k < 5, lean=8, yaw=turn)
            a.plant(foot, (target, y), on=12, yaw=turn * 0.5)
    a.yaw = 0
    return a.close()


LEAN = 43


def against(f, act, t):
    """Both palms flat on the wall at shoulder height."""
    p = f.pose
    f.box((0, WALL - 0.02, 0.95), (0.95, 0.04, 1.9), "guide")
    for s in SIDES:
        p.hold(s, None, Z, -Y, (s * 0.8, 0.5, -1), wrist=(s * 0.235, WALL + 0.052, HANDS))
    f.open_hands = SIDES


WALL, HANDS = -0.8, 1.25


def drive():
    """The body stays on one line while the legs trade places."""
    hip = (0, 0.2)
    height = 0.795
    spots = {s: (s * 0.085, 0.86) for s in SIDES}
    a = Act(spots, z=height, hip=hip, lean=LEAN, flat=38)
    a.set("gaze", 0.5)
    s = 1
    for beat in (0.56, 0.56, 0.44, 0.44, 0.36, 0.36, 0.36, 0.36, 0.44, 0.44):
        # One knee drives up as the other foot lands, then punches down over the rest of the beat.
        a.lift(-s, 46)
        a.swing(-s, 22, 84, toe=0, at=beat * 0.28)
        a.swing(-s, 56, 100, toe=8, at=beat * 0.52)
        a.swing(-s, 56, 100, toe=8, at=beat * 0.6)
        a.to(beat, height, hip=hip, lean=LEAN)
        a.plant(-s, spots[-s], on=40, flat=38)
        s = -s
    return a.close()


script("lateral bound", sideways(), az=154, el=14)
script("lateral bound and stick", sideways(True), az=154, el=14)
script("diagonal bound", travel(4, ZIGZAG, air=0.38), loop=False, preview=0.85, az=36, el=19)
script("uphill bound", climb(), decor=hill, loop=False, preview=0.85, az=72, el=11)
script("power skip for height", skip(3, hop=0.12, step=0.34, air=0.44, both=True), loop=False, preview=0.68, az=60, el=12)
script("power skip for distance", skip(3, hop=0.5, step=0.36, air=0.42, lean=12), loop=False, preview=0.68, az=64, el=12)
script("lateral skip", side_skip(), loop=False, preview=0.62, az=152, el=13)
script("backward skip", skip(4, hop=-0.2, step=-0.3, air=0.28, knee=(66, 88), low=0.83, lean=7, pull=(28, 62)), loop=False,
       preview=0.56, az=64, el=12)
script("fast skip", skip(4, hop=0, step=0, air=0.15, knee=(48, 80), low=0.86, high=0.875, beat=0.08, loop=True, swing=44),
       az=52, el=11)
script("carioca", grapevine(), az=22, el=17)
script("wall sprint drill", drive(), upper=against, az=74, el=11)
