"""Plyometrics over cones, hurdles, a bench and stairs, and on and off boxes."""
from .common import SIDES, X
from .flight import BACK, FORWARD, LAND, REACH, READY, REST, Act, scripts
from .plyo_bounds import opposite, travel
from .plyo_jumps import ONE, PAIR, behind_head, carrying, shift

script = scripts(__name__)
FEET = {1: (0.085, 0), -1: (-0.085, 0)}
SMALL = ((-20, 50, 14), (-48, 44, 16), (-20, 44, 14))


# Rows

def row(count, spot, *, single=False, air=0.36, tuck=(58, 92), low=0.76, dt=0.13, legs=None, arms=SMALL, z=0.76,
        ahead=0.12, behind=0.1, free=(6, 84)):
    """Jump through `spot(i)` with no pause between a landing and the next take-off."""
    side = legs or 1
    feet = {side: (side * 0.03, 0)} if single else FEET

    def at(i):
        return shift(feet, *spot(i))
    a = Act(at(0), arms=REST)
    if single:
        a.swing(-side, 14, 76)
    a.to(0.12)
    a.to(0.3, z - 0.02, arms=BACK)
    if single:
        a.swing(-side, *free)
    for i in range(count):
        a.jump(air, at(i + 1), ahead=ahead, behind=behind, lean=(14, 15, 15), arms=arms, on=16,
               mids={s: [(0.28, tuck[0] * 0.58, tuck[1] * 0.8), (0.5, *tuck), (0.78, tuck[0] * 0.92, tuck[1] * 0.7)] for s in feet})
        if i < count - 1:
            a.absorb(z, dt=dt, lean=17, arms=(26, 44, 14))
    a.absorb(low, arms=(-24, 40, 16))
    a.to(0.36, 0.906, arms=REST)
    if single:
        a.swing(-side, 14, 76)
    return a.close(0.15)


def cones(single=False):
    gap = 0.56 if single else 0.62
    a = row(3 if single else 4, lambda i: (0, -gap * i), single=single, air=0.34 if single else 0.36)
    for i in range(3 if single else 4):
        a.cone(0, -gap * (i + 0.5) - 0.056)
    return a


def hurdles():
    a = row(3, lambda i: (0, -0.86 * i), air=0.43, tuck=(72, 104), z=0.74, low=0.68, ahead=0.15, behind=0.14,
            arms=((-60, 40, 14), (-86, 40, 18), (-40, 40, 14)))
    for i in range(3):
        a.hurdle(0, -0.86 * (i + 0.5) - 0.056)
    return a


def zigzag():
    side, step = 0.27, 0.62
    a = row(4, lambda i: (side * (1 - 2 * (i % 2)), -step * i), air=0.43, tuck=(72, 104), z=0.74, low=0.68,
            arms=((-50, 46, 18), (-74, 44, 24), (-36, 44, 18)))
    for i in range(4):
        a.hurdle(0, -step * (i + 0.5) - 0.056, 45 if i % 2 else -45)
    return a


def sideways(xs, *, feet=FEET, air=0.38, tuck=(66, 102), z=0.76, dt=0.14, repeats=1):
    """Side to side through a list of positions, back to the first."""
    a = Act(shift(feet, x=xs[0]), z=z, arms=(20, 58, 16), lean=16)
    for _ in range(repeats):
        for x in xs[1:]:
            a.jump(air, shift(feet, x=x), ahead=0.1, behind=0.1, lean=(13, 14, 14), on=12,
                   arms=((-20, 60, 18), (-48, 56, 24), (-14, 56, 18)),
                   mids={s: [(0.28, tuck[0] * 0.62, tuck[1] * 0.8), (0.5, *tuck), (0.78, tuck[0] * 0.75, tuck[1] * 0.85)] for s in feet})
            a.absorb(z, dt=dt, lean=16, arms=(20, 58, 16))
    return a.close()


def cone_row():
    a = sideways([-0.9, -0.3, 0.3, 0.9, 0.3, -0.3, -0.9])
    for x in (-0.6, 0, 0.6):
        a.cone(x, -0.056)
    return a


def one_hurdle():
    a = sideways([-0.31, 0.31, -0.31], air=0.45, tuck=(84, 116), z=0.72, dt=0.16, repeats=2)
    a.hurdle(0, -0.056, 90)
    return a


def hurdle_line():
    """Out on one leg and back on the other, swapping with a step at each end."""
    gap, z = 0.6, 0.79
    a = Act({1: (-gap, 0)}, z=z, arms=(16, 62, 18), lean=16)
    a.swing(-1, 4, 88)
    x = -gap
    for s in (1, -1):
        for _ in range(2):
            x += s * gap
            a.jump(0.42, {s: (x, 0)}, ahead=0.11, behind=0.1, lean=(13, 15, 15), on=15,
                   arms=((-26, 62, 20), (-56, 58, 28), (-16, 58, 20)),
                   mids={s: [(0.28, 54, 92), (0.5, 86, 118), (0.78, 64, 98)]})
            a.swing(-s, 26, 96, at=-0.21)
            a.absorb(z, dt=0.17, lean=16, arms=(16, 62, 18))
            a.swing(-s, 4, 88)
        a.to(0.1, 0.83, hip=(x - s * 0.01, 0.06))
        a.plant(-s, (x + s * 0.02, 0), on=20)
        a.to(0.06, 0.83, moving=True)
        a.lift(s, 28)
        a.to(0.16, z, lean=16)
        a.swing(s, 4, 88)
    for x in (-gap / 2, gap / 2):
        a.hurdle(x, -0.056, 90)
    return a.close()


def over_bench():
    a = Act(PAIR)
    a.to(0.2)
    a.to(0.42, 0.62, arms=BACK)
    a.jump(0.58, shift(PAIR, y=-1.06), ahead=0.17, behind=0.16, lean=(18, 24, 20), arms=((-90, 20, 12), (-112, 24, 14), LAND),
           mids={s: [(0.28, 53, 84), (0.46, 112, 126), (0.72, 92, 92)] for s in SIDES}, reach=0.78)
    a.absorb(0.58, arms=(-30, 34, 15))
    a.to(0.2)
    a.to(0.42, 0.906, arms=REST)
    return a.close(0.2)


def bench_across(f, act, t):
    f.bench((0, -0.59, 0), 90)


def sprint(a, start, count=3, *, way=(0, -1), first=1, stride=0.62):
    """Short, low strides that lengthen, then a settled finish."""
    x, y = start
    s = first
    for i in range(count):
        length = stride + 0.1 * i
        x, y = x + way[0] * length, y + way[1] * length
        across = (-way[1] * s * 0.07, way[0] * s * 0.07)
        a.jump(0.15 + 0.01 * i, {s: (x + across[0], y + across[1])}, ahead=0.24, behind=0.02, lean=(26 - 4 * i, 23 - 4 * i, 22 - 4 * i),
               on=16, flat=5, off=44, arms=(opposite(-s, 20), opposite(-s, 50), opposite(-s, 58)),
               mids={s: [(0.2, 56, 92), (0.65, 50, 60)], -s: [(0.6, -16, 50)]})
        if i < count - 1:
            a.absorb(0.8, dt=0.1, lean=22 - 4 * i, moving=True, arms=opposite(-s, 20))
            a.swing(-s, 16, 104, at=-0.02)
            s = -s
    a.absorb(0.8, dt=0.12, lean=14, arms=opposite(-s, 24), moving=True)
    a.swing(-s, 6, 82)
    a.to(0.3, 0.87, lean=6)
    a.swing(-s, 14, 70)
    a.to(0.15)
    return a.close()


def hops_then_sprint():
    a = Act(shift(FEET, x=-0.24), z=0.8, arms=(16, 60, 16), lean=14)
    a.to(0.15)
    for x in (0.24, -0.24, 0.24):
        a.jump(0.33, shift(FEET, x=x), ahead=0.09, behind=0.09, lean=(12, 13, 14), on=15,
               arms=((-14, 60, 18), (-36, 58, 22), (-8, 58, 18)), mids={s: [(0.28, 48, 82), (0.5, 70, 108, 0, 10), (0.78, 48, 88, 0, -4)] for s in SIDES})
        a.absorb(0.78 if x < 0 or a.t < 1 else 0.7, dt=0.14, lean=16, arms=(16, 60, 16))
    a.to(0.12, 0.76, lean=30, hip=(0.24, -0.08), arms=opposite(-1, 40), moving=True)
    a.cone(0, -0.056)
    a.lift(1, 30)
    a.swing(1, 32, 78, at=0.08)
    a.to(0.1, 0.78, hip=(0.24, -0.15), lean=30, moving=True)
    return sprint(a, (0.24, 0))


RISE, TREAD = 0.17, 0.33


def stairs(single=False):
    """The shoe covers the tread, heel included."""
    count = 4
    feet = {1: (0.03, 0)} if single else FEET
    a = Act(shift(feet, y=0.05), arms=REST)
    if single:
        a.swing(-1, 14, 76)
    a.to(0.12)
    a.to(0.32, 0.74, arms=BACK, lean=24)
    for i in range(count):
        a.jump(0.36, shift(feet, y=-TREAD * (i + 1), z=RISE * (i + 1)), ahead=0.06, behind=0.0, lean=(14, 15, 18), on=4,
               arms=((-40, 44, 14), (-66, 40, 16), (-34, 40, 14)),
               mids={s: [(0.28, 53, 81), (0.45, 74, 104), (0.75, 58, 78)] for s in feet})
        if single:
            a.swing(-1, 30, 88, at=-0.2)
        if i < count - 1:
            a.absorb(0.7, dt=0.17, lean=24, arms=(24, 40, 14))
            if single:
                a.swing(-1, 4, 84)
    a.absorb(0.68, lean=24, arms=(-20, 40, 16))
    a.to(0.38, 0.906, arms=REST)
    if single:
        a.swing(-1, 14, 76)
    for i in range(count):
        last = i == count - 1
        depth = 0.62 if last else TREAD
        a.box(0, 0.1 - TREAD * (i + 1) - depth / 2, RISE * (i + 1), 0.95, depth)
    return a.close(0.15)


# On and off boxes

ON = -0.57  # where the shoes land for a box centred at -0.62


def onto(top, *, feet=PAIR, air=0.44, arms=((-80, 24, 12), (-100, 30, 14), (-48, 34, 14)), low=0.6, dip=0.66, single=False,
         hold=0.12, seat=False):
    a = Act(feet, z=0.5 if seat else 0.906, hip=(0, 0.42) if seat else None, lean=4 if seat else None, arms=REST)
    if single:
        a.swing(-1, 14, 78)
    a.to(0.15)
    if seat:
        a.to(0.36, 0.5, hip=(0, 0.41), lean=42, arms=BACK)
        a.to(0.14, 0.56, hip=(0, 0.27), lean=40, moving=True)
    else:
        a.to(0.4, dip, arms=BACK if arms else None)
    up = {s: (feet[s][0], ON, top) for s in feet}
    a.jump(air, up, ahead=0.12, behind=0.1, on=6, lean=(14, 20, 22), arms=arms, reach=0.72,
           mids={s: [(0.28, 46, 82), (0.45, 88, 116), (0.75, 72, 92)] for s in feet})
    if single:
        a.swing(-1, 34, 92, at=-0.2)
    a.absorb(low, arms=(-22, 40, 16) if arms else None)
    a.to(hold)
    a.to(0.36, 0.906, arms=REST if arms else None)
    if single:
        a.swing(-1, 12, 60)
    a.box(0, -0.62, top)
    return a


def up_and_down(top=0.42, **options):
    a = onto(top, **options)
    a.to(0.12)
    a.step_down(options.get("feet", PAIR), arms=REST if options.get("arms", 1) else None)
    if options.get("seat"):
        a.to(0.5, 0.5, hip=(0, 0.42), lean=4)
    return a.close(0.05)


def one_foot_up():
    a = onto(0.3, feet=ONE, single=True, air=0.4, low=0.68, dip=0.74)
    # The free foot goes back to the floor first, then the other joins it and lifts for the next jump.
    a.to(0.1)
    a.to(0.42, 0.56, hip=(0.0, -0.34), lean=20)
    a.swing(-1, 6, 84, at=-0.29)
    a.swing(-1, -14, 62, at=-0.15)
    a.plant(-1, (-0.1, 0.02), on=36)
    a.lift(1, 24)
    a.swing(1, 40, 104, at=0.1)
    a.swing(1, 6, 78, at=0.21)
    a.to(0.36, 0.89, hip=(-0.04, 0.0), lean=5)
    a.plant(1, ONE[1], on=8)
    a.to(0.16, 0.9, hip=(0.0, 0.0), moving=True)
    a.lift(-1, 20)
    a.to(0.2, 0.906)
    a.swing(-1, 14, 78)
    return a.close()


def beside(top=0.4):
    """Up from one side, down the other, and back again."""
    away = 0.62
    a = Act(shift(PAIR, x=-away))
    for way in (1, -1):
        a.to(0.12)
        a.to(0.34, 0.66, arms=BACK)
        a.jump(0.42, shift(PAIR, y=0.0, z=top), ahead=0.12, behind=0.1, on=6, lean=(12, 18, 22), reach=0.74,
               arms=((-64, 36, 18), (-86, 34, 24), (-40, 38, 18)),
               mids={s: [(0.28, 48, 87), (0.45, 86, 118), (0.75, 70, 92)] for s in SIDES})
        a.absorb(0.6, arms=(-20, 44, 18))
        a.to(0.34, 0.85, arms=REST)
        spots = shift(PAIR, x=way * away)
        a.step(way, spots[way], 0.38, 0.93, (way * 0.28, 0.03), on=34, path=[(0.3, 50, 112, 8, -10), (0.62, 44, 92, 18, -6)], lean=12)
        a.step(-way, spots[-way], 0.38, 0.88, (way * away, 0.0), path=[(0.27, 76, 134, 0, -24), (0.52, 70, 122, 0, -20), (0.75, 48, 84, 0, -8)], lean=5)
        a.to(0.14, 0.906)
    a.box(0, -0.056, top, 0.62, 0.52)
    return a.close()


def rebounds(top=0.3):
    a = Act(PAIR, z=0.7, arms=(34, 30, 12))
    up = shift(PAIR, y=ON + 0.03, z=top)
    for _ in range(2):
        a.jump(0.4, up, ahead=0.1, behind=0.08, on=10, lean=(12, 16, 18), reach=0.76, arms=((-60, 30, 12), (-84, 30, 14), (-40, 34, 14)),
               mids={s: [(0.28, 43, 77), (0.45, 74, 104), (0.75, 58, 80)] for s in SIDES})
        a.absorb(0.68, dt=0.17, arms=(10, 40, 14))
        a.jump(0.36, PAIR, ahead=0.12, behind=0.02, on=20, lean=(10, 10, 14), arms=((-20, 40, 14), (-34, 40, 18), (-10, 36, 14)), dt=0.17,
               mids={s: [(0.3, 24, 78), (0.65, 24, 50)] for s in SIDES}, extend=0.8)
        a.absorb(0.7, dt=0.15, arms=(34, 30, 12))
    a.box(0, -0.62, top)
    return a.close()


def up_and_over(top=0.32):
    a = Act(PAIR)
    a.to(0.15)
    a.to(0.36, 0.66, arms=BACK)
    a.jump(0.42, shift(PAIR, y=ON - 0.02, z=top), ahead=0.12, behind=0.1, on=8, lean=(14, 18, 20), reach=0.76,
           arms=((-70, 28, 12), (-92, 30, 14), (-40, 34, 14)),
           mids={s: [(0.28, 43, 81), (0.45, 78, 106), (0.75, 60, 82)] for s in SIDES})
    a.absorb(0.66, dt=0.17, arms=BACK, moving=True)
    a.jump(0.56, shift(PAIR, y=-1.52), ahead=0.14, behind=0.14, lean=(8, 9, 16), arms=(FORWARD, (-140, 14, 10), LAND),
           mids={s: [(0.3, 8, 36), (0.7, 34, 40)] for s in SIDES})
    a.absorb(0.58, arms=(-26, 34, 16))
    a.to(0.2)
    a.to(0.42, 0.906, arms=REST)
    a.box(0, -0.62, top)
    return a.close(0.2)


def skipping():
    top, gap = 0.26, 0.62
    spots = [(s * 0.07, -gap * i - 0.24 * (i == 4), top * (i % 2)) for i, s in enumerate((1, -1, 1, -1, 1))]
    a = travel(4, spots, air=0.4, knee=(82, 104), lean=(10, 8, 10), low=0.78,
               trail=((0.25, -18, 62), (0.55, -6, 104), (0.85, 14, 106)))
    for y in (-gap, -3 * gap):
        a.box(0, y - 0.05, top, 0.6, 0.44)
    return a


def push_off(*, switch=False, across=False, side=False, loaded=False, top=0.3, count=2):
    """Drive off the raised foot. `side` puts the box beside the body, `across` travels over it."""
    arms = None if loaded else ((-70, 40, 12), (-120, 30, 12), (-50, 40, 14))

    def stance(up):
        if across:
            return {up: (0, 0, top), -up: (-up * 0.42, 0, 0)}
        if side:
            return {1: (0, 0, top), -1: (-0.42, 0, 0)}
        return {up: (up * 0.085, -0.42, top), -up: (-up * 0.085, 0.06, 0)}

    def rest(up):
        return ((-up * 0.27 if across else -0.27), 0.08) if side or across else (0, 0.0)
    up = 1
    a = Act(stance(up), z=0.8, hip=rest(up), lean=16, arms=(30, 50, 14))
    for _ in range(count):
        a.to(0.1)
        low = rest(up)
        high = (stance(up)[up][0] - up * 0.05, 0.0) if side or across else (0, -0.36)
        a.to(0.2, 0.76, hip=low, lean=20, arms=(38, 44, 14) if arms else None)
        # The floor foot leaves first, so the raised leg does the lifting.
        a.to(0.13, 0.86, hip=(low[0] * 0.6 + high[0] * 0.4, low[1] * 0.6 + high[1] * 0.4), lean=14, moving=True)
        a.lift(-up, 40)
        a.swing(-up, *((6, 50, 12) if side or across else (-6, 48)), at=0.1)
        after = -up if switch or across else up
        land = stance(after)
        a.jump(0.4 if loaded else 0.46, land, leave=high, touch=(rest(after)[0], rest(after)[1] - 0.03), dt=0.2, on=14, off=40,
               lean=(6, 5, 12), arms=arms, reach=0.8,
               mids={s: ([(0.4, 50, 72), (0.8, 52, 74)] if s == after else [(0.45, 0, 40, 6), (0.8, 0, 26)]) for s in SIDES})
        a.absorb(0.72, hip=rest(after), lean=20, arms=(24, 50, 14) if arms else None)
        a.to(0.22, 0.8, hip=rest(after), lean=16, arms=(30, 50, 14) if arms else None)
        up = after
    if across or side:
        a.box(0, -0.056, top, 0.4, 0.5)
    else:
        a.box(0, -0.48, top, 0.62, 0.46)
    return a.close()


# Off a box

EDGE = 0.24  # shoes on a box whose front edge is at the origin
LANDING = shift(PAIR, y=-0.5)


def off_box(top, land=LANDING, **options):
    a = Act(shift(PAIR, y=EDGE, z=top))
    a.box(0, 0.3, top)
    a.to(0.2)
    return a.step_off(land, **options)


def drop_and_stick():
    a = off_box(0.45)
    a.absorb(0.56, lean=34, arms=(-34, 34, 16))
    a.to(1.0)
    a.to(0.45, 0.906, arms=REST)
    return a.close(0.15)


def rebound(top, low, air, *, dt=None, arms=(FORWARD, REACH, LAND), finish=0.64, stiff=False, dive=None, yaw=None, lean=(5, 6, 13)):
    a = off_box(top, arms=((-18, 34, 14), (-10, 34, 18), (30, 30, 14)), **(dict(on=20, flat=9, reach=0.812) if stiff else {}))
    a.absorb(low, dt=dt, arms=BACK if low > 0.5 else (14, 40, 14), lean=9 if stiff else None)
    a.jump(air, LANDING, arms=arms, lean=lean, yaw=yaw, flat=9 if stiff else 0, on=20 if stiff else 17, reach=0.81 if stiff else 0.8,
           dt=0.1 if stiff else None)
    a.absorb(finish, arms=(6, 30, 14) if finish > 0.5 else (-60, 30, 16))
    if finish < 0.5:
        a.to(0.3)
    a.to(0.4, 0.906, arms=REST)
    return a.close(0.15)


def box_to_box():
    a = off_box(0.42)
    a.absorb(0.62, arms=BACK)
    y = -1.15
    a.jump(0.46, shift(PAIR, y=y + 0.05, z=0.45), ahead=0.12, behind=0.1, on=6, lean=(12, 20, 22), reach=0.72,
           arms=((-80, 24, 12), (-104, 28, 14), (-48, 34, 14)),
           mids={s: [(0.28, 46, 84), (0.45, 92, 118), (0.75, 74, 94)] for s in SIDES})
    a.absorb(0.6, arms=(-22, 40, 16))
    a.to(0.12)
    a.to(0.4, 0.906, arms=REST)
    a.box(0, y, 0.45)
    return a.close(0.15)


def off_and_forward():
    a = off_box(0.42)
    a.absorb(0.6, arms=BACK, lean=36)
    a.jump(0.48, shift(LANDING, y=-1.15), ahead=0.18, behind=0.2, lean=(26, 20, 20),
           arms=((-100, 14, 10), (-128, 12, 10), (-75, 20, 12)), mids={s: [(0.35, 4, 62), (0.72, 58, 62)] for s in SIDES})
    a.absorb(0.6, arms=(-35, 34, 16), lean=32)
    a.to(0.2)
    a.to(0.42, 0.906, arms=REST)
    return a.close(0.15)


def off_and_away():
    a = off_box(0.42)
    a.absorb(0.62, arms=(20, 60, 16), lean=32)
    # Turn over the outside foot, then run.
    a.to(0.16, 0.74, yaw=70, hip=(0.1, -0.46), lean=28, arms=opposite(-1, 40), moving=True)
    a.lift(1, 24)
    a.swing(1, 30, 74, at=0.07)
    a.to(0.1, 0.78, hip=(0.12, -0.48), lean=28, moving=True)
    a.yaw = 90
    return sprint(a, (0.02, -0.5), way=(1, 0), first=1)


def one_leg_rebound():
    spot = {1: (0.052, -0.54)}
    a = Act(shift(PAIR, y=EDGE, z=0.25))
    a.box(0, 0.3, 0.25)
    a.to(0.2)
    a.step_off(spot, first=1)
    a.swing(-1, 26, 76)
    a.absorb(0.7, arms=BACK)
    a.jump(0.42, spot, arms=(FORWARD, REACH, LAND))
    a.swing(-1, 24, 80, at=-0.2)
    a.absorb(0.72, arms=(6, 30, 14))
    a.to(0.4, 0.906, arms=REST)
    a.swing(-1, 14, 76)
    return a.close(0.15)


script("cone hops", cones(), loop=False, preview=0.8, az=62, el=14)
script("single-leg cone hops", cones(True), loop=False, preview=0.8, side=1, az=62, el=14)
script("lateral cone hops", cone_row(), az=26, el=14)
script("hurdle hops", hurdles(), loop=False, preview=0.92, az=62, el=14)
script("lateral hurdle hop", one_hurdle(), az=28, el=14)
script("zigzag hurdle hops", zigzag(), loop=False, preview=0.88, az=76, el=24)
script("single-leg lateral hurdle hops", hurdle_line(), az=24, el=14)
script("bench jump-over", over_bench(), decor=bench_across, loop=False, preview=1.02, az=62, el=13)
script("side hop to sprint", hops_then_sprint(), loop=False, preview=0.55, az=40, el=16)
script("stair jumps", stairs(), loop=False, preview=0.95, az=70, el=13)
script("single-leg stair hops", stairs(True), loop=False, preview=0.95, side=1, az=70, el=13)
script("squat box jump", up_and_down(arms=None), upper=behind_head, az=62, el=14)
script("seated box jump", up_and_down(seat=True), decor=lambda f, act, t: f.bench((0, 0.42, 0), 90), az=62, el=14)
script("single-leg box jump", one_foot_up(), side=1, az=60, el=14)
script("lateral box jump", beside(), az=24, el=14)
script("rebound box jump", rebounds(), az=62, el=14)
script("box jump to leap", up_and_over(), loop=False, preview=1.65, az=62, el=14)
script("box skip", skipping(), loop=False, preview=0.62, az=64, el=14)
script("single-leg box push-off", push_off(count=2), side=1, az=62, el=13)
script("alternating box push-off", push_off(switch=True), az=62, el=13)
script("lateral box push-off", push_off(side=True), side=1, az=26, el=13)
script("side-to-side box push-off", push_off(across=True), az=26, el=13)
script("dumbbell box push-off", push_off(switch=True, loaded=True), upper=carrying, az=62, el=13)
script("depth drop", drop_and_stick(), loop=False, preview=1.5, az=60, el=13)
script("depth jump", rebound(0.45, 0.6, 0.56), loop=False, preview=1.5, az=60, el=12)
script("drop jump", rebound(0.24, 0.82, 0.44, dt=0.1, stiff=True, arms=((-60, 40, 12), (-92, 40, 14), (-30, 40, 13))),
       loop=False, preview=1.1, az=60, el=12)
script("depth jump to box", box_to_box(), loop=False, preview=1.5, az=66, el=13)
script("squat depth jump", rebound(0.42, 0.44, 0.5, finish=0.44), loop=False, preview=1.2, az=60, el=12)
script("depth jump to broad jump", off_and_forward(), loop=False, preview=1.5, az=64, el=13)
script("depth jump to lateral sprint", off_and_away(), loop=False, preview=1.9, az=30, el=15)
script("depth jump with half turn", rebound(0.42, 0.6, 0.54, yaw=180, arms=((-80, 40, 14), (-110, 40, 18), LAND)),
       loop=False, preview=1.45, az=60, el=13)
script("single-leg depth jump", one_leg_rebound(), loop=False, preview=1.35, side=1, az=60, el=12)
