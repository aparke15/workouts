"""Push-ups and pull-ups that leave the hands' support, plus the plank side hop."""
import math

from core_pose import settle
from mathutils import Vector
from pose import Pose, ease, lerp, rep, toe
from pulls import grasp, hang, legs, station
from pulls_props import BAR
from squats_pose import curve, hermite

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz
from .pushups import plank
from .squats import platform
from .tabletop import palm
from .throws import RADIUS

PULL = 11.4  # speed lost per second by shoulders turning about the toes
ARM = 0.592
WRIST = 0.032  # wrist above the surface under a flat palm


class Spot:
    """Where a flat palm lands: half-width, wrist height and the outward tilt of the hand."""

    def __init__(self, x, surface=0, tilt=0):
        self.x, self.z, self.tilt = x, surface + WRIST, tilt

    @property
    def top(self):
        """Shoulder height with the arm straight."""
        return self.z + math.sqrt(ARM ** 2 - (self.x - 0.236) ** 2)


def on_ball(angle=52):
    a = math.radians(angle)
    out = RADIUS + WRIST
    spot = Spot(out * math.sin(a), tilt=angle)
    spot.z = RADIUS + out * math.cos(a)
    return spot


class Press:
    """Shoulder height in seconds, with the hands planted or in the air."""

    def __init__(self, spot, height):
        self.t = 0
        self.knots = [(0, height, 0)]
        self.contacts = {s: [[-9, 0, spot]] for s in SIDES}

    def to(self, dt, height, speed=0):
        self.t += dt
        self.knots.append((self.t, height, speed))
        return self

    def release(self, sides=SIDES):
        for s in sides:
            self.contacts[s][-1][1] = self.t

    def catch(self, spot, sides=SIDES):
        for s in sides:
            self.contacts[s].append([self.t, 99, spot])

    def fall(self, spot, bend=0.02):
        """Whip the hands away and drop until they reach a lower spot."""
        start = self.knots[-1][1]
        self.release()
        dt = math.sqrt(2 * (start - spot.top + bend) / PULL)
        self.to(dt, spot.top - bend, -PULL * dt)
        self.catch(spot)
        return self

    def fly(self, dt, spot, *, push, bend=0.02):
        """Push for `push` seconds, leave with straight arms and catch on `spot`."""
        start = self.contacts[1][-1][2].top - 0.004
        end = spot.top - bend
        launch = (end - start) / dt + PULL * dt / 2
        self.to(push, start, launch)
        self.release()
        self.to(dt, end, launch - PULL * dt)
        self.catch(spot)
        return self

    def height(self, t):
        for a, b in zip(self.knots, self.knots[1:]):
            if t <= b[0]:
                return hermite(a[:2], b[:2], a[2], b[2], t)
        return self.knots[-1][1]

    def hand(self, s, t, lift):
        """Half-width, wrist height, tilt and how far the hand is through its flight."""
        for a, b in zip(self.contacts[s], [*self.contacts[s][1:], None]):
            if t <= a[1] or b is None:
                return a[2].x, a[2].z, a[2].tilt, 0
            if t < b[0]:
                u = (t - a[1]) / (b[0] - a[1])
                arc = 4 * u * (1 - u)
                k = ease(u)
                return (lerp(a[2].x, b[2].x, k), lerp(a[2].z, b[2].z, k) + lift * arc,
                        lerp(a[2].tilt, b[2].tilt, k), arc)


def press(rig, t, *, act, feet=0, knees=False, lift=0.06, pole=0.72, decor=None):
    time = t * act.t
    height = act.height(time)
    p = plank(rig, height, feet, knees)
    if knees:
        settle(p, ("thigh1", "shin1"), sink=0.0003)
    first = act.contacts[1][0][2]
    y = plank(rig, first.top, feet, knees).head("arm1").y
    for s in SIDES:
        x, z, tilt, arc = act.hand(s, time, lift)
        wrist = Vector((s * x, y + 0.02 * arc, z))
        shoulder = p.head(f"arm{s}")
        reach = wrist - shoulder
        if reach.length > ARM + 0.002:
            wrist = shoulder + reach * ((ARM + 0.002) / reach.length)
        turn = rz(s * 4) @ ry(s * tilt) @ rx(4 + 9 * arc)
        p.hold(s, None, turn @ -Y, turn @ -Z, (s * pole, 1, 0.21), wrist=wrist, forearm_roll=s * (64 - 0.3 * tilt))
    f = Frame(p, hands=SIDES)
    if decor:
        decor(f, y)
    return f


def rebound(spot, low, air, *, top=None):
    """An ordinary plyo push-up: one support, one flight per rep."""
    a = Press(spot, spot.top - 0.004)
    a.to(0.12, spot.top - 0.004)
    a.to(0.62, low)
    a.fly(air, spot, push=0.26)
    a.to(0.24, lerp(low, spot.top, 0.52))
    a.to(0.42, spot.top - 0.004)
    return a


STEP = 0.115
BOXES = Spot(0.42, STEP)
FLOOR = Spot(0.205)


def depth(low=0.29, offset=False):
    """Off the two boxes, catch between them, and explode back on top."""
    a = Press(BOXES, BOXES.top - 0.004)
    a.to(0.3, BOXES.top - 0.004)
    a.fall(FLOOR)
    a.to(0.26, low)
    a.fly(0.32, BOXES, push=0.27, bend=0.035)
    a.to(0.15, BOXES.top - 0.12)
    a.to(0.4, BOXES.top - 0.004)
    return a


def drop():
    """Only the catch is fast. The hands climb back up one at a time."""
    a = Press(BOXES, BOXES.top - 0.004)
    a.to(0.3, BOXES.top - 0.004)
    a.fall(FLOOR)
    a.to(0.34, 0.25)
    a.to(0.4, 0.25)
    a.to(0.7, FLOOR.top - 0.012)
    a.release([1])
    a.to(0.34, FLOOR.top - 0.012)
    a.catch(BOXES, [1])
    a.to(0.08, FLOOR.top - 0.008)
    a.release([-1])
    a.to(0.36, BOXES.top - 0.02)
    a.catch(BOXES, [-1])
    a.to(0.2, BOXES.top - 0.004)
    return a


def off_ball():
    ball, wide = on_ball(), Spot(0.31)
    a = Press(ball, ball.top - 0.004)
    a.to(0.25, ball.top - 0.004)
    a.fall(wide)
    a.to(0.3, 0.435)
    a.to(0.06, 0.435)
    a.fly(0.36, ball, push=0.2, bend=0.03)
    a.to(0.16, ball.top - 0.13)
    a.to(0.42, ball.top - 0.004)
    return a


def steps(f, y):
    for s in SIDES:
        platform(f, y - 0.07, STEP, 0.225, 0.36, s * (BOXES.x + 0.012))


def raised(f, y):
    steps(f, y)
    platform(f, 0.68, 0.4, 0.66, 0.42)


def wall(rig, t):
    """The body falls as one piece about the ankles and the hands leave the wall after the push."""
    time = t * 2.05
    lean = curve([(0, 2), (0.16, 2.2)], time) if time < 0.16 else (
        hermite((0.16, 2.2), (0.62, 14), 0, 44, time) if time < 0.62 else
        hermite((0.62, 14), (0.93, 24.5), 44, 0, time) if time < 0.93 else
        hermite((0.93, 24.5), (1.2, 14), 0, -46, time) if time < 1.2 else
        hermite((1.2, 14), (1.78, 2), -46, 0, time))
    p = Pose(rig)
    p.turn(rx(lean))
    p.place("shin1", p.rest("foot1"), (0.128, 0, 0.09))
    f = Frame(p, hands=SIDES)
    f.box((0, -0.948, 0.931), (0.934, 0.039, 1.862), "guide")
    away = 1 - ease(time / 0.62) if time < 0.62 else ease((time - 1.2) / 0.45)
    for s in SIDES:
        p.delta[f"foot{s}"] = rx(0)
        contact = Vector((s * 0.29, -0.896, 1.36))
        ready = p.head(f"arm{s}") + Vector((s * 0.03, -0.36, -0.13))
        turn = rx(4 + 14 * away)
        wrist = contact.lerp(ready, away)
        shoulder = p.head(f"arm{s}")
        if (wrist - shoulder).length > ARM:
            wrist = shoulder + (wrist - shoulder).normalized() * ARM
        p.hold(s, None, turn @ Z, turn @ -Y, (s * 0.83, 0.4, -1), wrist=wrist)
    return f


def side_hops(rig, t):
    """Hands stay planted while both feet spring from the plank to one side and across."""
    beat, hold = 0.44, 0.3
    count = 5
    time = t * (beat * count + hold)
    spots = [0, 1, -1, 1, -1, 0]
    k = min(count - 1, int(max(0, time - hold) / beat))
    v = max(0, time - hold - k * beat) / beat
    # Off the floor for the middle of every beat.
    u = ease((v - 0.22) / 0.6)
    fly = max(0, min(1, (v - 0.22) / 0.6))
    air = 4 * fly * (1 - fly)
    side = lerp(spots[k], spots[k + 1], u)
    tuck = lerp(abs(spots[k]), abs(spots[k + 1]), u)
    dip = math.sin(math.pi * min(1, v / 0.22)) if v < 0.22 else math.sin(math.pi * (v - 0.82) / 0.18) if v > 0.82 else 0
    top = 0.032 + ARM
    p = Pose(rig)
    lean = 74 + 7 * tuck + 5 * air * tuck
    p.turn(rz(-side * 9) @ rx(lean))
    middle = (p.head("arm1") + p.head("arm-1")) / 2
    p.root += Vector((0, -0.02 * tuck, top - 0.004)) - middle
    p.bend("head", rx(-10 * tuck))
    turn = rz(-side * 9)
    for s in SIDES:
        palm(p, s, (s * 0.236, 0, 0.032), (s * 0.4, 1, 0.1), yaw=s * 4)
        pitch = lerp(78, 52, tuck) + 12 * air
        shoe = turn @ rx(pitch) @ rz(s * 2)
        contact = Vector((side * 0.4 + s * 0.085, lerp(1.37, 0.62, tuck), 0.004 + 0.1 * air - 0.004 * dip))
        ankle = contact - shoe @ (toe(s) - p.rest(f"foot{s}"))
        hip = p.head(f"thigh{s}")
        if (ankle - hip).length > 0.829:
            ankle = hip + (ankle - hip).normalized() * 0.829
        p.leg(s, ankle, (side * 0.25 + s * 0.12, -0.7 * tuck, -1), shoe)
    return Frame(p, hands=SIDES)


def burst(rig, t, *, clap=False):
    """Pull hard enough to float above the grip, then catch and lower."""
    air = 0.4 if clap else 0.29
    release, gravity, top = 0.66, 9.81, 0.9
    span = 0.52  # metres the shoulders climb between the hang and the top
    speed = gravity * air / 2 / span
    land = release + air
    length = land + 1.45
    time = t * length
    rise = u = away = 0
    if time < release:
        lift = hermite((0.2, 0), (release, top), 0, speed, max(0.2, time))
    elif time < land:
        lift, w = top, time - release
        rise = gravity * w * (air - w) / 2
        u = w / air
        # The palms clear the bar within a sample of the release and come back in the last one.
        away = ease(min(w, air - w) / 0.045)
    elif time < land + 0.3:
        lift = hermite((land, top), (land + 0.3, 0.55), -speed, -0.75, time)
    else:
        lift = hermite((land + 0.3, 0.55), (land + 1.3, 0), -0.75, 0, min(time, land + 1.3))
    p = hang(rig, lift, down=0.52 + 0.48 * ease(lift * 4))
    legs(p, 4 * ease(lift * 2))
    if u:
        p.root.z += rise
        open_, meet = rep(u, 0, 0.3, 0.7, 1), rep(u, 0.02, 0.46, 0.54, 0.98) if clap else 0
        roll = -17 * lift - 4 * math.sin(math.pi * lift)
        for s in SIDES:
            hand = rx(roll) @ ry(180)
            grip = Vector((s * 0.31, 0.05 * away, BAR + 0.062 * open_))
            if clap:
                grip = grip.lerp(Vector((s * 0.02, 0.055, BAR + 0.135)), meet)
                hand = hand.to_quaternion().slerp((rx(12) @ ry(180) @ rz(s * 90)).to_quaternion(), meet).to_matrix()
            pole = (s * (0.92 - 0.24 * lift), -0.58, -0.2 - lift)
            grasp(p, s, grip, hand, pole)
    return Frame(p, station(), hands=SIDES if away > 0.5 else ())


def reps(name, act, **options):
    add(name, press, act=act, frames=round(act.t * 20), **options)


SEAT = 0.44
add("plank side hop", side_hops, frames=50, az=146, el=24)
add("wall plyo push-up", wall, frames=41, az=72, el=14)
reps("kneeling plyo push-up", rebound(Spot(0.303), 0.235, 0.27), knees=True, az=60, el=14)
reps("incline plyo push-up", rebound(Spot(0.303, SEAT), SEAT + 0.235, 0.27),
     decor=lambda f, y: f.bench((0, y - 0.076, 0), 90), az=60, el=14)
reps("depth push-up", depth(), decor=steps, lift=0.1, pole=0.5, az=40, el=18)
reps("feet-elevated depth push-up", depth(0.3), feet=0.4, decor=raised, lift=0.1, pole=0.5, az=44, el=18)
reps("drop push-up", drop(), decor=steps, lift=0.1, pole=0.5, az=40, el=18)
reps("medicine ball plyo push-up", off_ball(), lift=0.05, pole=0.6,
     decor=lambda f, y: f.ball((0, y - 0.035, RADIUS), RADIUS), az=42, el=15)
add("plyo pull-up", burst, frames=48, az=150, el=9)
add("clap pull-up", burst, clap=True, frames=50, az=34, el=11)
