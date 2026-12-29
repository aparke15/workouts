"""Timed contacts and ballistic flight, shared by the plyometric guides.

An `Act` is a script in seconds. It records where each shoe is planted and for
how long, how low the hips sink on each contact, and how long each flight
lasts. Take-off and landing heights come from the length of the planted leg,
and the hips follow gravity between them, so a shoe meets its surface at the
moment the script says it does. In the air an ankle is keyed from its hip.
"""
import math

from mathutils import Vector
from pose import IDENTITY, Pose, about, solve
from squats_pose import LEG, SOLE, STANDING, curve, foot_direction, hermite, trunk_lean

from . import add
from .common import Frame, SIDES, X, Y, Z, arm, rx, ry, rz
from .squats import platform

G = 9.81
THIGH, SHIN = 0.4143, 0.4211
HIP = 0.085  # hip joint to the midline
TOE_OUT = 4

# Upper arm swing (forward is negative), elbow bend and spread, in degrees.
REST = (4, 14, 10)
BACK = (48, 14, 10)
REACH = (-164, 10, 9)
FORWARD = (-96, 14, 9)
LAND = (-52, 30, 13)
READY = (12, 84, 13)

# Hips behind the ankles and trunk lean at a hip height over both feet.
SIT = [(0.30, 0.27), (0.48, 0.252), (0.606, 0.196), (0.75, 0.107), (STANDING, -0.004), (0.99, -0.06)]
LEAN = [(0.30, 42), (0.48, 38), (0.606, 32), (0.75, 20), (STANDING, 3), (0.99, 3)]


def shoe(s, yaw, pitch, roll=0, out=TOE_OUT):
    """A shoe with its heel lifted by `pitch` about the front of the sole."""
    lateral = Z.cross(foot_direction(s, out))
    return rz(yaw) @ ry(roll) @ about(lateral, pitch) @ rz(s * out)


def sole(s):
    return Vector((s * 0.031, -0.196, -0.082))


def swung(s, flex, knee, out=0, toe=24):
    """Ankle from the hip joint, facing -Y, plus the shoe's pitch."""
    def along(a):
        a = math.radians(a)
        return Vector((0, -math.sin(a), -math.cos(a)))
    ankle = ry(-s * out) @ (THIGH * along(flex) + SHIN * along(flex - knee)) + X * (s * 0.03)
    return ankle, knee - flex + toe


class Plant:
    def __init__(self, start, spot, yaw, on, flat, out=TOE_OUT):
        self.start, self.end = start, math.inf
        self.spot, self.yaw = Vector(spot), yaw
        self.on, self.flat, self.off = on, flat, flat
        self.out = out
        self.spin = 0

    def pitch(self, t):
        a, b = self.start, self.end
        if b - a < 0.3:
            keys = [(a, self.on), ((a + b) / 2, self.flat), (b, self.off)]
        else:
            keys = [(a, self.on), (a + 0.11, self.flat), (b - 0.17, self.flat), (b, self.off)]
        if math.isinf(b):
            keys = keys[:2]
        return curve(keys, t)

    def ankle(self, s, pitch):
        front = self.spot + Z * SOLE + rz(self.yaw + s * self.out) @ sole(s)
        turn = shoe(s, self.yaw + self.spin, pitch, out=self.out)
        return front - turn @ sole(s), turn


class Act:
    def __init__(self, feet, *, z=STANDING, yaw=0, hip=None, lean=None, arms=REST, flat=0, roll=0, out=TOE_OUT):
        self.t = 0
        self.out = out
        self.plants = {s: [] for s in SIDES}
        self.swings = {s: [] for s in SIDES}
        self.knots = []
        self.tracks = {}
        self.down = {}
        self.marks = {}
        self.slope = None  # ground height at a world Y
        self.boxes, self.cones, self.hurdles = [], [], []
        self.yaw = yaw
        self.set("yaw", yaw)
        for s, spot in feet.items():
            self.plant(s, spot, start=-9, flat=flat[s] if isinstance(flat, dict) else flat)
        self.to(0, z, hip=hip, lean=lean, arms=arms, roll=roll)

    # Equipment standing on the floor. `play` draws it and `clearance` measures against it.
    def box(self, x, y, top, width=0.62, length=0.52):
        self.boxes.append((x, y, top, width, length))

    def cone(self, x, y):
        self.cones.append((x, y))

    def hurdle(self, x, y, yaw=0):
        self.hurdles.append((x, y, yaw))

    # Scalar channels. Each is a monotone curve through its own keys.
    def set(self, name, value, at=0):
        """Key a channel. A second value at the same moment replaces the first."""
        time = self.t + at
        keys = [k for k in self.tracks.get(name, []) if abs(k[0] - time) > 1e-6]
        self.tracks[name] = sorted([*keys, (time, value)])

    def value(self, name, t, default=0):
        keys = self.tracks.get(name)
        return curve(keys, t) if keys else default

    def pose_arms(self, arms, at=0):
        for s in SIDES:
            values = arms[s] if isinstance(arms, dict) else arms
            for part, value in zip(("swing", "bend", "spread"), values):
                self.set(f"{part}{s}", value, at)

    def mark(self, name):
        self.marks[name] = self.t

    def plant(self, s, spot, *, start=None, on=17, flat=0, yaw=None):
        spot = tuple(spot) + (0,) * (3 - len(spot))
        foot = Plant(self.t if start is None else start, spot, self.yaw if yaw is None else yaw, on, flat, self.out)
        self.plants[s].append(foot)
        self.down[s] = foot

    def lift(self, s, off=36):
        foot = self.down.pop(s)
        foot.end, foot.off = self.t, off

    def swing(self, s, flex, knee, out=0, toe=24, at=0):
        """Key a leg that is off the floor. Knee bend and hip flexion in degrees."""
        self.swings[s].append((self.t + at, flex, knee, out, toe))
        self.swings[s].sort(key=lambda k: k[0])

    @property
    def base(self):
        return min(foot.spot.z for foot in self.down.values())

    def middle(self, feet=None):
        feet = feet or self.down
        mid = sum((f.spot for f in feet.values()), Vector()) / len(feet)
        if len(feet) == 1:
            # Balance on one leg with the hips drawn over that foot.
            s = next(iter(feet))
            mid = mid - rz(self.yaw) @ (X * s * 0.052)
        return mid

    def balance(self, height):
        mid = self.middle() + rz(self.yaw) @ (Y * curve(SIT, height))
        return mid.x, mid.y

    def to(self, dt, z=None, *, hip=None, lean=None, arms=None, roll=None, yaw=None, gaze=None,
           twist=None, spine=None, moving=False):
        """Reach a hip height above the lowest planted shoe, by default at rest."""
        self.t += dt
        if yaw is not None:
            self.yaw = yaw
            self.set("yaw", yaw)
        z = self.knots[-1][1] - self.base if z is None else z
        hip = self.balance(z) if hip is None else hip
        self.knots.append([self.t, self.base + z, 0, Vector((*hip, 0)), None if moving else Vector(), False])
        self.set("lean", curve(LEAN, z) if lean is None else lean)
        for name, value in dict(roll=roll, gaze=gaze, twist=twist, spine=spine).items():
            if value is not None:
                self.set(name, value)
        if arms:
            self.pose_arms(arms)
        return self

    def height(self, hip, feet, pitch, length):
        """Hip height that leaves each planted leg no longer than `length`."""
        tops = []
        for s, foot in feet.items():
            ankle = foot.ankle(s, pitch[s])[0]
            joint = Vector((*hip, 0)) + rz(self.yaw) @ (X * s * HIP)
            flat = (ankle - joint).xy.length
            tops.append(ankle.z + math.sqrt(max(0.01, length ** 2 - flat ** 2)))
        return min(tops)

    def jump(self, air, land, *, ahead=0.062, behind=None, dt=None, off=37, on=17, flat=0, reach=0.8,
             yaw=None, lean=(5, 9, 14), arms=(FORWARD, REACH, LAND), mids=None, extend=0.822,
             touch=None, leave=None, spring=2.1, launch=0.1):
        """Leave the floor on the planted feet and land on `land`.

        `air` is the time off the floor. None falls from an upward speed of `launch`,
        for a step off a box. `ahead` and `behind` place the hips from
        the feet along the direction of travel at take-off and touchdown.
        `mids` keys either leg in the air as (fraction, flexion, knee[, out, toe]).
        """
        start = self.middle()
        spots = {s: tuple(v) + (0,) * (3 - len(v)) for s, v in land.items()}
        landing = {s: Plant(0, v, self.yaw if yaw is None else yaw, on, flat, self.out) for s, v in spots.items()}
        previous = self.yaw
        if yaw is not None:
            self.yaw = yaw
        finish = self.middle(landing)
        self.yaw = previous
        face = rz(self.yaw) @ -Y
        path = finish - start
        path.z = 0
        way = path.normalized() if path.length > 0.12 else face
        toward = rz(self.yaw if yaw is None else yaw) @ -Y
        a = start + way * ahead if path.length > 0.12 else start + face * ahead
        if behind is None:
            behind = min(0.15, 0.13 * path.length) if path.length > 0.12 else -0.045
        b = finish - way * behind if path.length > 0.12 else finish - toward * behind
        if path.length > 0.12:
            # Travelling sideways, the hips still sit over the middle of the shoes.
            a += face * 0.05 * (1 - abs(way.dot(face)))
            b += toward * 0.05 * (1 - abs(way.dot(toward)))
        if leave is not None:
            a = Vector((*leave, 0))
        if touch is not None:
            b = Vector((*touch, 0))
        flatter = {s: max(off, foot.flat) for s, foot in self.down.items()}
        z0 = self.height(a.xy, self.down, flatter, extend)
        z1 = self.height(b.xy, landing, {s: max(on, flat) for s in landing}, reach)
        if air is None:
            air = (launch + math.sqrt(launch ** 2 + 2 * G * (z0 - z1))) / G
        launch = (z1 - z0) / air + G * air / 2
        impact = launch - G * air
        t, z = self.knots[-1][:2]
        rise = z0 - z
        assert launch > 0, ("too short a flight to climb", launch)
        if dt is None:
            dt = min(0.36, max(0.05, spring * rise / launch))
        self.air = air
        speed = Vector((b.x - a.x, b.y - a.y, 0)) / air
        self.t = t + dt
        self.set("yaw", self.yaw)
        self.knots.append([self.t, z0, launch, Vector((a.x, a.y, 0)), speed, True])
        self.set("lean", lean[0])
        self.set("lean", lean[1], air / 2)
        if arms:
            self.pose_arms(arms[0])
            self.pose_arms(arms[1], air * 0.5)
        going = list(self.down)
        for s in going:
            self.lift(s, flatter[s])
        middles = mids if mids is not None else {s: [(0.5, 13, 25)] for s in SIDES if s in going or s in land}
        for s, keys in middles.items():
            for u, *pose in keys:
                self.swing(s, *pose, at=u * air)
        self.t += air
        if yaw is not None:
            self.yaw = yaw
        self.set("yaw", self.yaw)
        for s, spot in spots.items():
            self.plant(s, spot, on=max(on, flat), flat=flat)
        self.knots.append([self.t, z1, impact, Vector((b.x, b.y, 0)), speed, False])
        self.set("lean", lean[2])
        if arms:
            self.pose_arms(arms[2])
        return self

    def absorb(self, low, dt=None, **kwargs):
        """Sink into the landing until the hips stop at `low` above the shoes."""
        t, z, v = self.knots[-1][:3]
        drop = z - self.base - low
        if dt is None:
            dt = max(0.05, 2.15 * drop / -v)
        return self.to(dt, low, **kwargs)

    def step(self, s, spot, dt, z, hip, *, knee=(34, 62), path=None, on=8, flat=0, off=34, yaw=None, moving=True, **kwargs):
        """Walk one foot to a new spot. `z` is a world height, since the feet may stand on different levels."""
        self.lift(s, off)
        for u, *pose in path or [(0.5, *knee)]:
            self.swing(s, *pose, at=dt * u)
        self.to(dt, z - self.base, hip=hip, moving=moving, **kwargs)
        self.plant(s, spot, on=max(on, flat), flat=flat, yaw=yaw)
        return self

    def step_down(self, spots, *, first=1, dt=0.42, arms=REST, z=0.9):
        """Off a box and back to the floor, one foot at a time."""
        top = self.middle()
        floor = sum((Vector(tuple(v)[:2]) for v in spots.values()), Vector((0, 0))) / 2
        half = top.xy.lerp(floor, 0.6)
        self.step(first, spots[first], dt, z, half, on=38, path=[(0.3, 10, 94), (0.65, -12, 74)], lean=16, arms=arms)
        self.step(-first, spots[-first], dt * 0.9, 0.88, floor, lean=6, path=[(0.3, 46, 112, 0, -6), (0.6, 8, 82, 0, 8)])
        return self.to(0.2, 0.906)

    def step_off(self, land, *, first=1, lean=(9, 8, 14), arms=((-18, 34, 14), (-30, 34, 18), (20, 30, 14)), **kwargs):
        """Walk off the front of a box and fall. The feet land together."""
        self.lift(first, 24)
        self.swing(first, 30, 34, 0, 8, at=0.22)
        stance = self.middle()
        way = rz(self.yaw) @ -Y
        self.to(0.3, 0.862, hip=(stance + way * 0.13).xy, lean=7, moving=True)
        falling = {first: [(0.02, 32, 32, 0, 8), (0.6, 17, 27, 0, 14)], -first: [(0.38, 8, 58, 0, 4), (0.7, 14, 44, 0, 10)]}
        self.jump(None, land, ahead=0.27, behind=kwargs.pop("behind", 0.0), dt=0.15, off=40, extend=0.77, lean=lean,
                  arms=arms, mids={s: falling[s] for s in SIDES}, **kwargs)
        return self

    def close(self, dt=0):
        self.t += dt
        self.length = self.t
        return self

    def hips(self, t):
        knots = self.knots
        i = 0
        while i + 2 < len(knots) and t >= knots[i + 1][0]:
            i += 1
        if len(knots) == 1:
            return knots[0][3] + Z * knots[0][1]
        a, b = knots[i], knots[i + 1]
        if t >= b[0]:
            return b[3] + Z * b[1]

        def velocity(k):
            if knots[k][4] is not None:
                return knots[k][4]
            left, right = knots[max(0, k - 1)], knots[min(len(knots) - 1, k + 1)]
            return (right[3] - left[3]) / max(0.01, right[0] - left[0])
        if a[5]:
            u = t - a[0]
            return a[3] + a[4] * u + Z * (a[1] + a[2] * u - G * u * u / 2)
        height = hermite((a[0], a[1]), (b[0], b[1]), a[2], b[2], t)
        va, vb = velocity(i), velocity(i + 1)
        place = [hermite((a[0], a[3][k]), (b[0], b[3][k]), va[k], vb[k], t) for k in range(2)]
        return Vector((*place, height))

    def frame(self, t):
        return rz(self.value("yaw", t)) @ ry(self.value("roll", t))

    def leg(self, s, t):
        """World ankle, shoe and the plant holding it down, if any."""
        before = after = None
        for foot in self.plants[s]:
            if foot.start <= t <= foot.end:
                # A standing foot may also raise its heel or pivot on the ball.
                pitch = max(foot.pitch(t), self.value(f"heel{s}", t))
                foot.spin = self.value(f"spin{s}", t)
                return (*foot.ankle(s, pitch), foot, pitch)
            if foot.end < t:
                before = foot
            elif after is None:
                after = foot
        first = before.end if before else -math.inf
        last = after.start if after else math.inf
        keys = [(time, *swung(s, *pose), 0) for time, *pose in self.swings[s] if first < time < last]
        for foot, time in ((before, first), (after, last)):
            if foot:
                pitch = foot.off if foot is before else foot.on
                frame = self.frame(time)
                joint = self.hips(time) + frame @ (X * s * HIP)
                rel = frame.transposed() @ (foot.ankle(s, pitch)[0] - joint)
                keys.append((time, rel, pitch, foot.yaw - self.value("yaw", time)))
        keys.sort(key=lambda k: k[0])
        def at(time):
            return Vector([curve([(k[0], k[1][axis]) for k in keys], time) for axis in range(3)])

        # Keys can sit closer together than a leg can turn round, so average over a few
        # hundredths of a second. The window closes at each end to keep the contacts exact.
        reach = max(0, min(0.05, (t - first) * 0.7, (last - t) * 0.7))
        rel = (at(t - reach) + at(t) * 2 + at(t + reach)) / 4
        if rel.length > LEG:
            rel *= LEG / rel.length
        pitch, yaw = (curve([(k[0], k[i]) for k in keys], t) for i in (2, 3))
        frame = self.frame(t)
        joint = self.hips(t) + frame @ (X * s * HIP)
        return joint + frame @ rel, shoe(s, self.value("yaw", t) + yaw, pitch, self.value("roll", t), self.out), None, pitch


def free_arms(f, act, time, sides=SIDES):
    turn = rz(act.value("yaw", time))
    for s in sides:
        swing, bend, spread = (act.value(f"{k}{s}", time) for k in ("swing", "bend", "spread"))
        arm(f.pose, s, turn @ ry(act.value("roll", time) * 0.6) @ rx(swing) @ ry(-s * spread),
            turn @ rx(swing - bend) @ ry(-s * spread * 0.7))


def play(rig, t, *, act, upper=None, decor=None, knees=None, splay=None):
    """Pose one sample. `upper` replaces the free arms and `decor` adds the equipment."""
    time = t * act.length
    p = Pose(rig)
    trunk_lean(p, act.value("lean", time), act.value("spine", time), act.value("gaze", time, 0.35))
    twist = act.value("twist", time)
    if twist:
        axis = p.delta["spine"]
        p.bend("spine", axis @ rz(twist) @ axis.transposed())
        p.bend("head", rz(-twist * 0.7))
    frame = act.frame(time)
    p.turn(frame)
    p.hips(act.hips(time))
    legs = {}
    for s in SIDES:
        ankle, turn, plant, pitch = act.leg(s, time)
        if not plant:
            # Neither end of a swinging shoe may dip through the floor.
            low = min((turn @ Vector((0, y, -SOLE))).z for y in (-0.19, 0.075))
            ground = act.slope(ankle.y) if act.slope else 0
            ankle.z = max(ankle.z, ground + 0.012 - low)
        if plant:
            hip = p.head(f"thigh{s}")

            def spare(angle):
                return LEG - (plant.ankle(s, angle)[0] - hip).length
            if spare(pitch) < 0 and spare(70) > 0:
                # A trailing heel peels off the floor before the leg runs out.
                ankle, turn = plant.ankle(s, solve(spare, pitch, 70, 24))
        legs[s] = ankle, turn, plant
    for s, (ankle, _, plant) in legs.items():
        if plant:
            hip = p.head(f"thigh{s}")
            p.root.z += min(0, ankle.z + math.sqrt(max(0, 0.829 ** 2 - (ankle - hip).xy.length_squared)) - hip.z)
    for s, (ankle, turn, plant) in legs.items():
        axis = ankle - p.head(f"thigh{s}")
        if axis.length > 0.829:
            ankle = p.head(f"thigh{s}") + axis * (0.829 / axis.length)
        side = frame @ X
        wide = splay(act, time) if splay else knees if knees is not None else max(0.064, math.tan(math.radians(act.out)))
        pole = axis.normalized().cross(side) + side * (s * wide)
        p.leg(s, ankle, pole, turn)
    f = Frame(p)
    (upper or free_arms)(f, act, time)
    for x, y, top, width, length in act.boxes:
        platform(f, y, top, width, length, x)
    for x, y in act.cones:
        cone(f, x, y)
    for spot in act.hurdles:
        hurdle(f, *spot)
    if decor:
        decor(f, act, time)
    return f


def clearance(f, act):
    """Smallest gap between a shoe and the equipment under or beside it. Negative is inside."""
    gap = math.inf
    for s in SIDES:
        ankle, turn = f.pose.head(f"foot{s}"), f.pose.delta[f"foot{s}"]
        for x in (-0.03, 0.035):
            for y in (-0.19, -0.1, 0, 0.07):
                point = ankle + turn @ Vector((s * x, y, -SOLE))
                for cx, cy, top, width, length in act.boxes:
                    inside = min(width / 2 - abs(point.x - cx), length / 2 - abs(point.y - cy))
                    if inside > 0:
                        gap = min(gap, max(point.z - top, -inside))
                for cx, cy in act.cones:
                    if math.hypot(point.x - cx, point.y - cy) < 0.05:
                        gap = min(gap, point.z - 0.2)
                for cx, cy, yaw in act.hurdles:
                    local = rz(-yaw) @ (point - Vector((cx, cy, 0)))
                    if abs(local.x) < 0.4 and abs(local.y) < 0.02:
                        gap = min(gap, point.z - 0.3)
    return gap


def scripts(module):
    """Register scripts at real speed under the calling module, for `export_webgl.py --family`."""
    def sample(rig, t, **options):
        return play(rig, t, **options)
    sample.__module__ = module

    def script(name, act, *, preview=None, loop=True, **options):
        """`preview` is given in seconds."""
        add(name, sample, act=act, loop=loop, frames=round(act.length * 20),
            preview=None if preview is None else round(preview / act.length, 3), **options)
    return script


# Equipment

def cone(f, x, y, z=0):
    f.item("cone", (x, y, z), IDENTITY)


def hurdle(f, x, y, yaw=0):
    f.item("hurdle", (x, y, 0), rz(yaw))


def line(f, start, end):
    """Tape on the floor."""
    a, b = Vector(start), Vector(end)
    way = b - a
    f.box((a + b) / 2 + Z * 0.002, (way.length, 0.045, 0.004), "band", rz(math.degrees(math.atan2(way.y, way.x))))
