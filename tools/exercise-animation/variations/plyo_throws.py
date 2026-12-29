"""Medicine ball throws from the feet: to a wall, straight up, at the floor, or away down the room."""
import math

from mathutils import Vector
from pose import Pose, ease, lerp

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, rz
from .flight import G, REST, Act, free_arms, play
from .plyo_bounds import opposite
from .plyo_boxes import sprint
from .throws import RADIUS, cradle

STAGGER = {1: (0.15, -0.2), -1: (-0.15, 0.24)}
WIDE = {1: (0.21, 0), -1: (-0.21, 0)}
SMALL = 0.085  # a light ball for one hand


# Ball flights. Each takes the release and catch points, seconds since the release and the time away.

def arc(a, b, u, span):
    point = a.lerp(b, u)
    point.z += G / 2 * span ** 2 * u * (1 - u)
    return point


def straight(a, b, t, span):
    return arc(a, b, t / span, span)


def off_wall(distance, share=0.42, radius=RADIUS, axis=1, sign=-1):
    """Gravity acts throughout. The wall only reverses the horizontal speed."""
    def path(a, b, t, span):
        u = t / span
        point = arc(a, b, u, span)
        contact = sign * (distance - radius)
        point[axis] = lerp(a[axis], contact, u / share) if u < share else lerp(contact, b[axis], (u - share) / (1 - share))
        return point
    return path


def away(spot, fall, *, bounce=0.3, roll=(0, -0.45), rest=0.7, radius=RADIUS):
    """To the floor at `spot`, one low bounce, and a short roll."""
    spot = Vector((*spot, radius))

    def path(a, _, t, span):
        if t < fall:
            return arc(a, spot, t / fall, fall)
        t -= fall
        way = Vector((*roll, 0))
        if t < bounce:
            return arc(spot, spot + way * 0.55, t / bounce, bounce)
        u = min(1, (t - bounce) / rest)
        return spot + way * (0.55 + 0.45 * (1 - (1 - u) ** 2))
    return path


def drop_and_stay(fall):
    """Dead on the floor until the hands collect it."""
    def path(a, b, t, _):
        return arc(a, b, min(1, t / fall), fall)
    return path


class Hands:
    """Arm channels and ball flights over a timeline in seconds."""

    def begin(self, build, radius):
        self.build, self.radius = build, radius
        self.flights = []
        self.points = {}
        self.probe = None

    def hands(self, pitch, span, yaw=None, at=0):
        self.set("pitch", pitch, at)
        self.set("span", span, at)
        if yaw is not None:
            self.set("aim", yaw, at)
        return self

    def release(self, path):
        self.flights.append([self.t, math.inf, path])
        return self

    def catch(self):
        self.flights[-1][1] = self.t
        return self

    def spread(self, t):
        """The palms part once the ball has gone and close again just before it returns."""
        for start, end, _ in self.flights:
            if start < t < end:
                return 0.055 * min(1, (t - start) / 0.12, (end - t) / 0.1)
        return 0

    def held(self, rig, t):
        """The ball between the hands at a given time."""
        if t not in self.points:
            self.probe = t
            self.build(rig, t)
        return self.points[t]

    def finish(self, f, t, center):
        """Record where the hands are, or draw the ball wherever it is."""
        if self.probe is not None:
            self.points[self.probe] = center.copy()
            self.probe = None
            return
        rig = f.pose.rig
        for start, end, path in self.flights:
            if start < t < end:
                last = self.held(rig, end) if end < math.inf else None
                center = path(self.held(rig, start), last, t - start, end - start)
        f.ball(center, self.radius)
        f.open_hands = SIDES


def carry(p, pitch, span, yaw, spread):
    """`cradle`, drawn in where the turned or parted hands would run out of arm."""
    middle = (p.head("arm1") + p.head("arm-1")) / 2
    turn = rz(yaw) @ rx(-pitch)
    while span > 0.3:
        fingers = turn @ rx(-164 * (0.665 - span)) @ -Y
        wrists = [middle + turn @ Vector((s * (RADIUS + 0.019 + spread), -span, 0)) - fingers * 0.085 for s in SIDES]
        if max((w - p.head(f"arm{s}")).length for s, w in zip(SIDES, wrists)) < 0.599:
            break
        span -= 0.005
    return cradle(p, pitch, span, yaw=yaw, spread=spread)


def both(f, act, t):
    """Two palms on the ball, easing into free arms where the `hold` channel falls."""
    p = f.pose
    center = carry(p, act.value("pitch", t), act.value("span", t), act.value("aim", t), act.spread(t))
    hold = act.value("hold", t, 1)
    if hold < 1:
        bones = [f"{bone}{s}" for s in SIDES for bone in ("arm", "forearm", "hand")]
        held = {bone: p.delta[bone].to_quaternion() for bone in bones}
        free_arms(f, act, t)
        for bone in bones:
            p.delta[bone] = p.delta[bone].to_quaternion().slerp(held[bone], hold).to_matrix()
    act.finish(f, t, center)


class Toss(Act, Hands):
    def __init__(self, feet, *, upper=both, decor=None, radius=RADIUS, **options):
        super().__init__(feet, **options)
        self.upper, self.decor = upper, decor
        self.begin(lambda rig, t: play(rig, t / self.length, act=self, upper=self.upper), radius)


def standing(rig, t, *, act):
    return play(rig, t, act=act, upper=act.upper, decor=act.decor)


def register(name, act, sample=standing, *, loop=True, preview=None, **options):
    """`preview` is given in seconds."""
    add(name, sample, act=act, loop=loop, frames=round(act.length * 20),
        preview=None if preview is None else round(preview / act.length, 3), **options)


def wall_at(distance, height=2.3, width=1.0):
    return lambda f, act, t: f.box((0, -distance - 0.025, height / 2), (width, 0.05, height), "guide")


def shift_y(feet, y):
    return {s: (v[0], v[1] + y) for s, v in feet.items()}


# To a wall

def chest_pass():
    a = Toss(STAGGER, z=0.82, hip=(0, 0.06), lean=6, decor=wall_at(1.95))
    a.hands(-14, 0.3)
    a.to(0.22, 0.8, hip=(0, 0.11), lean=3)
    a.set("heel-1", 0)
    a.hands(-14, 0.292)
    a.to(0.24, 0.83, hip=(0, -0.05), lean=11)
    a.set("heel-1", 14)
    a.hands(3, 0.655)
    a.release(off_wall(1.95))
    a.to(0.2, 0.83, hip=(0, -0.06), lean=11)
    a.hands(4, 0.655)
    a.to(0.26, 0.82, hip=(0, 0.0), lean=8)
    a.hands(2, 0.6)
    a.catch()
    a.to(0.26, 0.81, hip=(0, 0.08), lean=5)
    a.set("heel-1", 0)
    a.hands(-14, 0.31)
    a.to(0.12, 0.82, hip=(0, 0.06), lean=6)
    a.hands(-14, 0.3)
    return a.close()


def overhead():
    a = Toss(STAGGER, z=0.85, hip=(0, 0.03), lean=2, decor=wall_at(2.0, 2.5))
    a.hands(62, 0.5)
    a.to(0.34, 0.83, hip=(0, 0.1), lean=-11, spine=-9)
    a.hands(134, 0.43)
    a.to(0.08, 0.83, hip=(0, 0.1), lean=-11)
    a.set("heel-1", 0)
    a.hands(134, 0.43)
    a.to(0.27, 0.86, hip=(0, -0.06), lean=15, spine=6)
    a.hands(42, 0.652)
    a.set("heel-1", 20)
    a.release(off_wall(2.0))
    a.to(0.2, 0.85, hip=(0, -0.06), lean=18)
    a.hands(18, 0.62)
    a.to(0.3, 0.86, hip=(0, 0.0), lean=5, spine=0)
    a.hands(48, 0.61)
    a.catch()
    a.to(0.2, 0.85, hip=(0, 0.03), lean=2)
    a.set("heel-1", 0)
    a.hands(62, 0.5)
    return a.close()


def diagonal():
    """Over one shoulder, off the wall, and back over the other."""
    a = Toss({1: (0.21, -0.02), -1: (-0.21, -0.02)}, z=0.82, hip=(0.05, 0.05), lean=-3, decor=wall_at(1.95, 2.4, 1.4))
    a.set("twist", 27)
    a.hands(62, 0.42, 72)
    for s in (1, -1):
        a.to(0.12, 0.82, lean=-3, twist=s * 27, hip=(s * 0.05, 0.05))
        a.hands(60, 0.41, s * 78)
        a.to(0.28, 0.84, lean=15, twist=-s * 14, hip=(-s * 0.04, -0.03))
        a.hands(22, 0.652, -s * 8)
        a.release(off_wall(1.95))
        a.to(0.18, 0.84, lean=16, twist=-s * 20, hip=(-s * 0.05, -0.03))
        a.hands(12, 0.62, -s * 14)
        a.to(0.32, 0.84, lean=4, twist=-s * 10, hip=(-s * 0.04, 0.02))
        a.hands(48, 0.61, -s * 16)
        a.catch()
        a.to(0.3, 0.82, lean=-3, twist=-s * 27, hip=(-s * 0.05, 0.05))
        a.hands(62, 0.42, -s * 72)
    return a.close()


# Up and back

def backward():
    a = Toss({1: (0.24, 0), -1: (-0.24, 0)}, out=12)
    a.set("gaze", 0.35)
    a.hands(-38, 0.55)
    a.to(0.2)
    a.hands(-42, 0.55)
    a.to(0.5, 0.56, lean=48)
    a.hands(-103, 0.62)
    a.to(0.08, 0.56, lean=48)
    a.hands(-103, 0.62)
    a.set("gaze", 0.35)
    a.jump(0.3, {1: (0.24, 0.04), -1: (-0.24, 0.04)}, leave=(0, -0.02), touch=(0, 0.02), dt=0.33, lean=(-6, -14, 2),
           arms=None, mids={s: [(0.5, 6, 24, 6)] for s in SIDES})
    a.hands(20, 0.655, at=-0.42)
    a.hands(92, 0.655, at=-0.25)
    a.hands(118, 0.64, at=-0.08)
    a.flights.append([a.t - 0.25, math.inf, away((0, 1.75), 0.7, roll=(0, 0.45))])
    a.absorb(0.8, lean=4)
    a.hands(104, 0.64)
    a.set("hold", 1)
    a.pose_arms(REST)
    a.to(0.5, 0.906)
    a.set("hold", 0)
    a.hands(20, 0.6)
    return a.close(0.5)


def upward(push=False):
    """Straight up from the squat. The scoop starts between the legs, the push at the chest."""
    a = Toss(WIDE, out=9)
    low = (-8, 0.3) if push else (-96, 0.62)
    a.hands(*((-14, 0.3) if push else (-46, 0.56)))
    a.set("gaze", 0.35)
    a.to(0.2)
    a.to(0.46, 0.6 if push else 0.54, lean=30 if push else 46)
    a.hands(*low)
    a.to(0.06, 0.6 if push else 0.54, lean=30 if push else 46)
    a.hands(*low)
    a.set("gaze", 0.35)
    a.jump(0.3, WIDE, dt=0.3, leave=(0, -0.02), touch=(0, 0), lean=(4, 2, 7), arms=None,
           mids={s: [(0.5, 4, 14, 4)] for s in SIDES})
    a.set("gaze", -0.9, -0.12)
    a.hands(*((52, 0.36) if push else (22, 0.655)), at=-0.4)
    a.hands(83, 0.655, at=-0.26)
    a.flights.append([a.t - 0.26, math.inf,
                      away((0, -0.62 if push else -0.72), 1.18, roll=(0, -0.2), bounce=0.34, rest=0.4)])
    a.hands(82, 0.65)
    a.absorb(0.8, lean=9)
    a.set("hold", 1, 0.08)
    a.pose_arms((-60, 40, 16))
    # Clear the landing spot.
    back = shift_y(WIDE, 0.34)
    a.to(0.12, 0.84, lean=6)
    a.step(1, back[1], 0.24, 0.86, (0, 0.2), knee=(14, 48), lean=4)
    a.step(-1, back[-1], 0.24, 0.87, (0, 0.34), knee=(14, 48), lean=4)
    a.set("hold", 0)
    a.set("gaze", 0.5)
    a.to(0.25, 0.906, arms=REST)
    a.set("gaze", 0.9)
    return a.close(0.75)


# Down the room

def pass_and_run():
    a = Toss({1: (0.15, 0), -1: (-0.15, 0)}, z=0.76)
    a.hands(-12, 0.3)
    a.to(0.25)
    a.step(-1, (-0.1, -0.42), 0.26, 0.76, (0, -0.12), knee=(40, 62), lean=22)
    a.set("heel1", 0)
    a.hands(-12, 0.3)
    a.to(0.18, 0.79, hip=(0, -0.36), lean=30, moving=True)
    a.set("heel1", 34)
    a.hands(10, 0.655)
    a.release(away((0, -2.75), 0.5, roll=(0, -0.95), rest=0.9))
    a.lift(1, 40)
    a.set("hold", 1, 0.06)
    a.set("hold", 0, 0.32)
    a.hands(4, 0.65, at=0.2)
    a.swing(1, 34, 80, at=0.09)
    a.to(0.11, 0.8, hip=(0, -0.55), lean=28, moving=True)
    return sprint(a, (0, -0.42), 3, first=1)


def scooping(f, act, t):
    """The far hand leaves the floor and both close on the ball as it rises to the chest."""
    p = f.pose
    lift = ease((t - 0.5) / 0.34)
    if lift >= 1:
        both(f, act, t)
        return
    shoulders = (p.head("arm1") + p.head("arm-1")) / 2
    held = shoulders + rx(-act.value("pitch", t)) @ (-Y * act.value("span", t))
    center = Vector((0.03, -0.62, RADIUS)).lerp(held, lift)
    center.z += 0.03 * math.sin(math.pi * lift)
    on = ease((t - 0.24) / 0.34)
    for s in SIDES:
        shoulder = p.head(f"arm{s}")
        grip = center + X * (s * (RADIUS + 0.019))
        far = grip - shoulder
        if s == 1 or on >= 1:
            if far.length > 0.655:
                grip = shoulder + far * (0.655 / far.length)
            p.hold(s, grip, far, -s * X, (s * 0.7, 0.5, 0.2))
            continue
        target = Vector((-0.25, -0.44, 0.032)).lerp(center + Vector((-RADIUS - 0.03, 0.09, 0.06)), on)
        target.z += 0.05 * math.sin(math.pi * on)
        reach = target - shoulder
        if reach.length > 0.59:
            target = shoulder + reach * (0.59 / reach.length)
        p.hold(s, None, (-Y).lerp(far.normalized(), on), (-Z).lerp(X, on), Vector((s * 0.5, 1, 0.3)).lerp(Vector((s * 0.7, 0.5, 0.2)), on), wrist=target)
    act.finish(f, t, center)


def three_point():
    """From one hand down, the ball comes up on the first step and leaves on the second."""
    a = Toss({1: (0.12, -0.1), -1: (-0.12, 0.3)}, upper=scooping, z=0.52, hip=(0, 0.24), lean=68, flat={1: 12, -1: 40})
    a.set("gaze", 0.6)
    a.hands(-40, 0.5)
    a.to(0.42)
    a.hands(-40, 0.5)
    # First step, off the rear foot.
    a.step(-1, (-0.1, -0.5), 0.36, 0.7, (0, -0.2), knee=(62, 98), lean=42, off=46)
    a.hands(-16, 0.32)
    a.to(0.1, 0.74, hip=(0, -0.42), lean=34, moving=True)
    # Second step, and the pass as it lands.
    a.step(1, (0.1, -1.06), 0.26, 0.78, (0, -0.84), knee=(54, 84), lean=26, off=46)
    a.hands(-12, 0.3, at=-0.08)
    a.to(0.13, 0.8, hip=(0, -1.02), lean=26, moving=True)
    a.hands(8, 0.655)
    a.release(away((0, -3.0), 0.5, roll=(0, -0.8), rest=0.8))
    a.set("hold", 1, 0.08)
    a.set("hold", 0, 0.36)
    a.pose_arms(opposite(-1, 24), 0.3)
    a.step(-1, (-0.1, -1.6), 0.28, 0.82, (0, -1.4), knee=(46, 76), lean=16, off=46)
    a.to(0.1, 0.82, hip=(0, -1.56), lean=12, moving=True)
    a.step(1, (0.1, -1.66), 0.3, 0.88, (0, -1.66), knee=(30, 60), lean=6)
    a.to(0.25, 0.9, arms=REST)
    return a.close(0.2)


# Slams

def slam(*, toss=False, cross=False):
    """Up onto the toes, then fold hard and throw the ball at the floor."""
    a = Toss({1: (0.22, 0), -1: (-0.22, 0)}, out=10)
    a.set("twist", 0)
    a.hands(-10, 0.31, 0)
    a.to(0.12)

    def heels(value, at=0):
        for s in SIDES:
            a.set(f"heel{s}", value, at)
    if toss:
        a.to(0.22, 0.84, lean=8)
        a.hands(-22, 0.36)
        a.to(0.2, 0.92, lean=-1)
        a.hands(52, 0.5)
        a.set("gaze", 0.3)
        a.release(straight)
        a.to(0.34, 0.95, lean=-6, gaze=-0.5)
        a.hands(78, 0.655)
        a.catch()
        heels(0, -0.45)
        heels(20)
        a.to(0.1, 0.945, lean=-8, gaze=0.3)
        a.hands(86, 0.65)
    else:
        a.to(0.5, 0.95, lean=-5, twist=22, hip=(0.05, -0.04))
        a.hands(66, 0.64, 58)
        heels(0, -0.3)
        heels(20)
        a.to(0.06, 0.95, lean=-7, hip=(0.05, -0.04))
        a.hands(68, 0.64, 62)
    side = -52 if cross else 0
    a.to(0.24, 0.72, lean=46, twist=-34 if cross else 0, gaze=0.4, hip=(-0.06, 0.14) if cross else None)
    a.hands(-18, 0.61, side * 0.8)
    heels(0)
    a.release(drop_and_stay(0.2))
    a.to(0.2, 0.5, lean=58, twist=-44 if cross else 0, hip=(-0.07, 0.22) if cross else None)
    a.hands(-42, 0.56, side)
    low = (-54 if cross else -60, 0.65, side)
    a.to(0.3, 0.44, lean=58, hip=(-0.08, 0.24) if cross else None)
    a.hands(*low)
    a.catch()
    a.to(0.08, 0.44, lean=58, hip=(-0.08, 0.24) if cross else None)
    a.hands(*low)
    a.set("span", 0.5, 0.32)
    a.to(0.62, 0.906, lean=3, twist=0)
    a.hands(-10, 0.31, 0)
    a.to(0.1)
    return a.close()


# One hand

def one_hand(f, act, t, center, out, axis, pole, roll=None):
    """An open palm against the ball, on its `out` side."""
    grip = center + out * (act.radius + 0.017)
    shoulder = f.pose.head("arm1")
    far = grip - shoulder
    if far.length > 0.65:
        move = shoulder + far * (0.65 / far.length) - grip
        grip, center = grip + move, center + move
    f.pose.hold(1, grip, axis, -out, pole, forearm_roll=roll)
    act.finish(f, t, center)


def shot_arm(f, act, t):
    """The elbow stays behind the ball, which leaves along the line of the punch."""
    p = f.pose
    free_arms(f, act, t, (-1,))
    k = act.value("punch", t)
    shoulder = p.head("arm1")
    aim = Vector((-0.06, -math.cos(math.radians(32)), math.sin(math.radians(32)))).normalized()
    chest = p.delta["spine"]
    start = shoulder + chest @ Vector((0.03, -0.17, 0.1))
    center = start.lerp(shoulder + aim * 0.6, k)
    back = (chest @ Vector((0.25, 0.75, -0.6))).normalized().lerp(-aim, ease(k * 1.6)).normalized()
    up = (chest @ Vector((0.1, 0.3, 1))).lerp(Vector((0, 0.5, 1)), k)
    one_hand(f, act, t, center, back, up - back * up.dot(back), chest @ Vector((1, 0.5, -0.8)))


def shot_put():
    """Side-on. The back hip starts it and the far foot turns with it."""
    a = Toss({1: (0.05, 0.3), -1: (-0.02, -0.34)}, upper=shot_arm, z=0.82, hip=(0.02, 0.02), yaw=78, lean=6, radius=0.1)

    def still():
        a.set("punch", 0)
        a.set("spin1", 0)
        a.set("heel1", 0)
    still()
    a.pose_arms({1: REST, -1: (-78, 20, 14)})
    a.set("twist", 0)
    a.to(0.25)
    a.to(0.42, 0.68, hip=(0.04, 0.12), lean=16, twist=16)
    a.pose_arms({1: REST, -1: (-70, 30, 14)})
    still()
    a.to(0.06, 0.68, hip=(0.04, 0.12), lean=16)
    a.to(0.32, 0.87, hip=(0.0, -0.13), lean=8, yaw=14, twist=-14)
    a.pose_arms({1: REST, -1: (26, 88, 18)})
    a.set("punch", 0.08, -0.14)
    a.set("punch", 1)
    a.set("spin1", -52)
    a.set("heel1", 44)
    a.release(away((-0.1, -2.35), 0.58, roll=(0, -0.5), rest=0.8, radius=0.1))
    a.to(0.22, 0.87, hip=(0.0, -0.17), lean=13, yaw=4, twist=-22)
    a.set("punch", 1)
    a.to(0.55, 0.86, hip=(0.0, -0.1), lean=5, yaw=20, twist=0)
    a.set("punch", 0.55)
    a.pose_arms({1: REST, -1: (10, 50, 14)})
    a.set("heel1", 40)
    return a.close(0.5)


def cocked_arm(f, act, t):
    """Upper arm level and forearm upright, then the hand comes through behind the ball."""
    p = f.pose
    free_arms(f, act, t, (-1,))
    k = act.value("punch", t)
    shoulder = p.head("arm1")
    chest = p.delta["spine"]
    start = shoulder + chest @ Vector((0.27, -0.02, 0.33))
    end = shoulder + Vector((-0.03, -0.58, 0.12))
    center = start.lerp(end, k) + Vector((0.02, 0, 0.09)) * math.sin(math.pi * k)
    back = (chest @ Vector((0, 1, -0.12))).lerp(Vector((0, 1, -0.25)), k).normalized()
    up = (chest @ Z).lerp(Vector((0, -0.55, 1)), k)
    one_hand(f, act, t, center, back, up - back * up.dot(back), chest @ Vector((1, 0.25 + 0.4 * k, -0.35)))


def one_arm():
    front, tucked = {1: REST, -1: (-46, 60, 16)}, {1: REST, -1: (18, 74, 16)}
    a = Toss({1: (0.16, 0.24), -1: (-0.16, -0.22)}, upper=cocked_arm, z=0.85, hip=(0, 0.05), lean=2, arms=front,
             radius=SMALL, decor=wall_at(1.9, 2.2))
    a.set("twist", 20)
    a.set("punch", 0)
    a.to(0.14, 0.84, hip=(0, 0.08), lean=0, twist=24)
    a.set("punch", 0)
    a.set("heel1", 0)
    a.to(0.24, 0.86, hip=(0, -0.04), lean=9, twist=-18, arms=tucked)
    a.set("punch", 0.12, -0.12)
    a.set("punch", 1)
    a.set("heel1", 22)
    a.release(off_wall(1.9, radius=SMALL))
    a.to(0.16, 0.86, hip=(0, -0.05), lean=10, twist=-22)
    a.set("punch", 1)
    a.to(0.32, 0.86, hip=(0, 0.0), lean=5, twist=-4)
    a.set("punch", 0.72)
    a.catch()
    a.to(0.34, 0.85, hip=(0, 0.05), lean=2, twist=20, arms=front)
    a.set("punch", 0)
    a.set("heel1", 0)
    return a.close()


def sweeping_arm(f, act, t):
    p = f.pose
    free_arms(f, act, t, (-1,))
    around = rz(act.value("sweep", t))
    center = p.head("arm1") + around @ rx(-act.value("pitch", t)) @ (-Y * act.value("span", t))
    one_hand(f, act, t, center, around @ X, around @ -Y, around @ Vector((0.7, 0.25, -0.7)))


def backhand():
    """The wall is on the throwing side. The catch carries the arm across and the sweep sends it back."""
    a = Toss({1: (0.24, 0), -1: (-0.24, 0)}, upper=sweeping_arm, z=0.8, hip=(0.02, 0.07), lean=10,
             arms={1: REST, -1: (-14, 74, 20)}, radius=SMALL,
             decor=lambda f, act, t: f.box((1.985, -0.05, 1.05), (0.05, 1.0, 2.1), "guide"))

    def swing(angle, span, pitch):
        a.set("sweep", angle)
        a.hands(pitch, span)
    a.set("twist", -26)
    swing(-34, 0.42, -22)
    a.to(0.12, 0.79, hip=(-0.02, 0.07), lean=10, twist=-28)
    swing(-36, 0.42, -22)
    a.to(0.3, 0.82, hip=(0.05, 0.05), lean=8, twist=16)
    swing(74, 0.6, -2)
    a.release(off_wall(1.96, radius=SMALL, axis=0, sign=1))
    a.to(0.14, 0.82, hip=(0.06, 0.05), lean=8, twist=22)
    swing(96, 0.61, 6)
    a.to(0.34, 0.82, hip=(0.05, 0.05), lean=8, twist=16)
    swing(80, 0.59, -4)
    a.catch()
    a.to(0.42, 0.8, hip=(0.02, 0.07), lean=10, twist=-26)
    swing(-34, 0.42, -22)
    return a.close()


# Rowing

def rowing_hands(f, act, t):
    """The elbows travel up and back past the ribs while the ball floats at the top."""
    p = f.pose
    lift = act.value("row", t)
    shoulders = (p.head("arm1") + p.head("arm-1")) / 2
    center = shoulders + Vector((0, 0.02 + 0.13 * lift, lerp(-0.64, -0.3, lift)))
    for s in SIDES:
        grip = center + X * (s * (RADIUS + 0.019 + act.spread(t) * 0.8))
        p.hold(s, grip, Vector((0, -0.15 - 0.6 * lift, -1)), -s * X, (s * 0.55, 1, 0.5), forearm_roll=s * 20)
    act.finish(f, t, center)


def row_and_catch():
    a = Toss({1: (0.17, 0), -1: (-0.17, 0)}, upper=rowing_hands, z=0.74, hip=(0, 0.25), lean=68, out=8)
    a.set("row", 0)
    a.set("gaze", 0.4)

    def go(dt, row):
        a.to(dt, 0.74, hip=(0, 0.25), lean=68)
        a.set("row", row)
    go(0.3, 0)
    go(0.3, 0.93)
    a.release(straight)
    go(0.12, 1)
    go(0.16, 0.9)
    a.catch()
    go(0.62, 0)
    return a.close(0.1)


register("medicine ball chest pass", chest_pass(), az=66, el=12)
register("medicine ball overhead throw", overhead(), az=68, el=12)
register("medicine ball diagonal throw", diagonal(), az=62, el=15)
register("medicine ball backward overhead throw", backward(), loop=False, preview=1.24, az=72, el=12)
register("medicine ball vertical scoop throw", upward(), loop=False, preview=1.1, az=56, el=9)
register("medicine ball vertical push throw", upward(True), loop=False, preview=1.1, az=56, el=9)
register("medicine ball chest pass to sprint", pass_and_run(), loop=False, preview=0.67, az=62, el=14)
register("medicine ball three-point chest pass", three_point(), loop=False, preview=1.27, az=62, el=14)
register("medicine ball toss to slam", slam(toss=True), az=54, el=11)
register("medicine ball cross slam", slam(cross=True), side=1, az=36, el=13)
register("medicine ball shot put", shot_put(), loop=False, preview=1.05, side=1, az=66, el=13)
register("one-arm medicine ball throw", one_arm(), side=1, az=58, el=13)
register("one-arm backhand medicine ball throw", backhand(), side=1, az=146, el=17)
register("medicine ball row and catch", row_and_catch(), az=52, el=12)
