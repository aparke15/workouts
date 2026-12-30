"""Medicine ball work on the floor, on the knees, and with a partner."""
import math

from core_pose import settle
from mathutils import Vector
from pose import Pose

from .common import Frame, SIDES, X, Y, Z, rx, rz
from .crunches import body, planted
from .flight import Act, play
from .plyo_throws import SMALL, Hands, arc, away, both, one_hand, register, straight
from .squats import platform
from .throws import RADIUS


def to_partner(there, out, held, dip):
    """`there` is where a partner holds the ball and `dip` how far it carries on into the hands."""
    there, dip = Vector(there), Vector(dip)

    def path(a, b, t, span):
        if t < out:
            return arc(a, there, t / out, out)
        if t < out + held:
            return there + dip * math.sin(math.pi * (t - out) / held)
        back = span - out - held
        return arc(there, b, (t - out - held) / back, back)
    return path


class Line(Act, Hands):
    """Channels without planted feet, for work on the floor. `pose` builds the body below the arms."""

    def __init__(self, pose, *, decor=None, radius=RADIUS, upper=both):
        self.t, self.tracks = 0, {}
        self.pose, self.decor, self.upper = pose, decor, upper

        def build(rig, t):
            f = pose(rig, self, t)
            upper(f, self, t)
            return f
        self.begin(build, radius)

    def go(self, dt, pitch=None, span=None, **channels):
        self.t += dt
        if pitch is not None:
            self.hands(pitch, span)
        for name, value in channels.items():
            self.set(name, value)
        return self

    def dip(self, t, out, held):
        """0 to 1 and back while the partner's hands give with the ball."""
        for start, _, _ in self.flights:
            if start + out < t < start + out + held:
                return math.sin(math.pi * (t - start - out) / held)
        return 0


def lying(rig, t, *, act):
    time = t * act.length
    f = act.build(rig, time)
    if act.decor:
        act.decor(f, act, time)
    return f


# A partner is a plain grey figure, so the demonstrator stays the one to watch.

def figure(f, p):
    def limb(a, b, radius):
        f.tube(a, b, radius, "guide")
    hips = (p.head("thigh1") + p.head("thigh-1")) / 2
    neck = p.point("spine", (0, 0.01, 1.46))
    limb(hips - (neck - hips).normalized() * 0.04, neck, 0.112)
    head = p.point("head", (0, -0.02, 1.69))
    limb(neck, head, 0.05)
    f.ball(head, 0.1, "guide")
    for s in SIDES:
        limb(p.head(f"arm{s}"), p.head(f"forearm{s}"), 0.044)
        limb(p.head(f"forearm{s}"), p.point(f"hand{s}", p.grip(s)), 0.035)
        limb(p.head(f"thigh{s}"), p.head(f"shin{s}"), 0.066)
        limb(p.head(f"shin{s}"), p.head(f"foot{s}"), 0.046)
        f.box(p.point(f"foot{s}", (s * 0.11, -0.06, 0.045)), (0.09, 0.26, 0.085), "guide", p.delta[f"foot{s}"])


def helper(f, ball, *, y, floor=0, lean=12, height=0.86, back=0.05, facing=180):
    """Standing at `y` and facing the demonstrator, hands on `ball`."""
    p = Pose(f.pose.rig)
    turn = rz(facing)
    p.turn(turn @ rx(lean))
    p.bend("head", turn @ rx(16) @ turn.transposed())
    ahead = turn @ -Y
    p.hips(Vector((0, y, floor + height)) - ahead * back)
    for s in SIDES:
        across = turn @ (s * X)
        p.leg(s, Vector((0, y, floor + 0.09)) + across * 0.17, across * 0.1 + ahead, turn @ rz(s * 8))
        reach = ball - p.head(f"arm{s}")
        grip = ball + across * (RADIUS + 0.015)
        far = grip - p.head(f"arm{s}")
        if far.length > 0.66:
            grip = p.head(f"arm{s}") + far * (0.66 / far.length)
        p.hold(s, grip, reach, -across, across * 0.6 - Z)
    figure(f, p)


# Lying and sitting

def reclined(rig, act, t):
    """`up` runs from lying at 0 to sitting at 1."""
    up = act.value("up", t)
    p = body(rig, 82 * up, 4 - 69 * up ** 1.48, -6 + 17 * math.sin(math.pi * up) + 7 * up)
    planted(p, 0.421, 0.17)
    return Frame(p)


def supine_up():
    a = Line(reclined)
    a.set("up", 0)
    a.hands(90, 0.31)
    a.go(0.15, 90, 0.305)
    a.go(0.26, 90, 0.655).release(straight)
    a.go(0.3, 90, 0.64)
    a.go(0.46, 90, 0.64).catch()
    a.go(0.36, 90, 0.31)
    return a.close()


def supine_dropped():
    there = Vector((0, 0.55, 1.33))

    def partner(f, act, t):
        helper(f, there + Z * (0.05 * act.dip(t, 0.36, 0.5)), y=1.13, lean=30, height=0.84, back=0.16, facing=0)
    a = Line(reclined, decor=partner)
    a.set("up", 0)
    a.hands(88, 0.4)
    a.go(0.2, 88, 0.31)
    a.go(0.05, 88, 0.31)
    a.go(0.25, 88, 0.655).release(to_partner(there, 0.36, 0.5, (0, 0, 0.05)))
    a.go(0.3, 88, 0.63)
    a.go(0.86, 88, 0.64).catch()
    a.go(0.14, 88, 0.4)
    return a.close()


def seated_trade(long=False):
    """A partner stands in front. Either the arms do the work or the trunk does."""
    there = Vector((0, -1.5, 1.12))
    out, wait = 0.32, 0.4

    def partner(f, act, t):
        helper(f, there - Y * (0.09 * act.dip(t, out, wait)), y=-1.98, lean=7, height=0.85, back=0.03)
    a = Line(reclined, decor=partner)
    path = to_partner(there, out, wait, (0, -0.09, 0))
    if long:
        a.hands(33, 0.63)
        a.set("up", 0.42)
        a.go(0.16, 40, 0.62, up=0.4)
        a.go(0.27, 21, 0.655, up=0.63).release(path)
        a.go(0.3, 22, 0.65, up=0.66)
        a.go(0.74, 24, 0.645, up=0.6).catch()
        a.go(0.33, 33, 0.63, up=0.42)
    else:
        a.hands(14, 0.31)
        a.set("up", 0.5)
        a.go(0.14, 14, 0.3)
        a.go(0.24, 24, 0.655).release(path)
        a.go(0.24, 24, 0.65)
        a.go(0.76, 24, 0.6).catch()
        a.go(0.26, 14, 0.31, up=0.5)
    return a.close()


def situp_throw():
    a = Line(reclined)
    a.set("up", 0)
    a.hands(181, 0.64)
    a.go(0.35, 181, 0.64, up=0)
    a.go(0.36, 96, 0.648, up=0.62)
    a.go(0.16, 38, 0.655, up=0.9).release(away((0, -1.95), 0.46, roll=(0, -0.5), rest=0.7))
    a.go(0.2, 6, 0.65, up=1)
    a.go(0.35, -4, 0.62, up=0.97)
    a.go(0.5, -20, 0.56, up=0.93)
    return a.close(0.3)


def single_overhead(f, act, t):
    """The ball sits in one palm from behind the head to the release. The other arm counterbalances."""
    p = f.pose
    turn, other = rx(-act.value("pitch", t)), rx(-act.value("other", t))
    center = p.head("arm1") + turn @ Vector((0.03, -act.value("span", t), 0))
    p.hold(-1, None, other @ -Y, X, (-0.6, 0.2, -0.6), wrist=p.head("arm-1") + other @ Vector((-0.12, -0.56, 0)))
    # Palm under the ball while it is behind the head, behind it at the release.
    out = (turn @ Vector((0, 0.12, 1))).normalized()
    one_hand(f, act, t, center, out, turn @ Vector((0, -1, 0.12)), turn @ Vector((0.8, 0, -0.6)))


def one_arm_situp():
    a = Line(reclined, upper=single_overhead, radius=SMALL)
    a.set("up", 0)
    a.set("other", 40)
    a.hands(176, 0.58)
    a.go(0.35, 176, 0.58, up=0, other=40)
    a.go(0.36, 104, 0.6, up=0.62, other=10)
    a.go(0.16, 44, 0.61, up=0.9, other=-4)
    a.release(away((0.15, -1.95), 0.46, roll=(0, -0.5), rest=0.7, radius=SMALL))
    a.go(0.2, 8, 0.6, up=1, other=-12)
    a.go(0.35, -6, 0.58, up=0.97, other=-14)
    a.go(0.5, -20, 0.55, up=0.93, other=-20)
    return a.close(0.3)


def upright(rig, act, t):
    p = body(rig, 88, -58, -12)
    planted(p, 0.5, 0.17)
    return Frame(p)


def overhead_toss():
    there = Vector((0, 0.0, 1.62))

    def partner(f, act, t):
        back = f.pose.point("spine", (0, 0.13, 1.2)).y
        platform(f, back + 0.33, 0.46, 0.8, 0.62)
        helper(f, there + Z * (0.05 * act.dip(t, 0.3, 0.5)), y=back + 0.3, floor=0.46, lean=40, height=0.83, back=0.19, facing=0)
    a = Line(upright, decor=partner)
    a.hands(82, 0.5)
    a.go(0.16, 88, 0.42)
    a.go(0.05, 88, 0.42)
    a.go(0.24, 84, 0.655).release(to_partner(there, 0.3, 0.5, (0, 0, 0.05)))
    a.go(0.3, 84, 0.65)
    a.go(0.76, 84, 0.65).catch()
    a.go(0.2, 82, 0.5)
    return a.close()


# From the knees

def kneeling(rig, act, t):
    thigh, trunk = act.value("thigh", t), act.value("trunk", t)
    p = Pose(rig)
    p.turn(rx(trunk))
    for s in SIDES:
        p.delta[f"thigh{s}"] = rx(thigh)
        p.delta[f"shin{s}"] = rx(88)
        p.delta[f"foot{s}"] = rx(146.5) @ rz(-s * 4)
    p.bend("head", rx(-0.4 * trunk))
    p.place("thigh1", p.rest("shin1"), (0.108, 0, 0.0625))
    settle(p, ("thigh1", "shin1"), sink=0.0003)
    return Frame(p)


def pass_then_catch(f, act, t):
    """After the pass the open hands go down to the floor and take the weight."""
    p = f.pose
    both(f, act, t)
    plant = act.value("floor", t)
    if plant <= 0:
        return
    for s in SIDES:
        bones = [f"{bone}{s}" for bone in ("arm", "forearm", "hand")]
        start = [p.delta[b].to_quaternion() for b in bones]
        shoulder = p.head(f"arm{s}")
        target = Vector((s * 0.29, -0.94, 0.032))
        far = target - shoulder
        if far.length > 0.592:
            target = shoulder + far * (0.592 / far.length)
        p.hold(s, None, rx(4) @ -Y, rx(4) @ -Z, (s * 0.8, 1, 0.3), wrist=target, forearm_roll=s * 64)
        for b, q in zip(bones, start):
            p.delta[b] = q.slerp(p.delta[b].to_quaternion(), plant).to_matrix()


def kneel_and_fall():
    """The hips drive the pass and the body follows it down onto the hands."""
    a = Line(kneeling, upper=pass_then_catch)
    a.set("thigh", 0)
    a.set("trunk", 0)
    a.hands(-14, 0.3)
    a.go(0.25, -14, 0.3, thigh=0, trunk=0)
    a.go(0.4, -14, 0.295, thigh=-27, trunk=24)
    a.go(0.05, -14, 0.295, thigh=-27, trunk=24)
    a.go(0.28, 6, 0.655, thigh=10, trunk=16).release(away((0, -2.25), 0.46, roll=(0, -0.6), rest=0.7))
    a.go(0.14, 0, 0.65, thigh=21, trunk=27, floor=0)
    a.go(0.2, -30, 0.6, thigh=46, trunk=50, floor=1)
    a.go(0.24, thigh=65, trunk=67)
    a.go(0.2, thigh=65, trunk=67)
    a.go(0.5, thigh=52, trunk=53)
    return a.close(0.25)


# Back to back

APART = 0.31  # half the distance between the two people
LOOP = 2.8


def turn_at(t):
    """-1 at the hand-over on one side and +1 on the other. The ball is carried on the way up."""
    return -math.cos(math.tau * t / LOOP)


def carried(t):
    k = turn_at(t)
    angle = math.radians(90 * k)
    return Vector((0.47 * math.sin(angle), APART - (APART + 0.44) * max(0, math.cos(angle)) ** 0.9, 1.06))


def swapped(point):
    """The same place from the partner's side."""
    middle = Vector((0, APART, 0))
    return rz(180) @ (point - middle) + middle


def follow_ball(f, act, t):
    """Hands on the ball while carrying it, slightly open on the empty way back."""
    p = f.pose
    half = LOOP / 2
    spare = 0 if t <= half else 0.03 * math.sin(math.pi * (t - half) / half)
    chest = p.delta["spine"]
    center = carried(t)
    for s in SIDES:
        out = chest @ (s * X)
        grip = center + out * (RADIUS + 0.019 + spare)
        far = grip - p.head(f"arm{s}")
        if far.length > 0.655:
            grip = p.head(f"arm{s}") + far * (0.655 / far.length)
        p.hold(s, grip, far, -out, chest @ Vector((s * 0.7, 0.35, -1)))
    f.open_hands = SIDES


def other_half(f, act, t):
    """Both people run the same turn half a loop apart, so the ball always has somewhere to go."""
    q = (t + LOOP / 2) % LOOP
    g = play(f.pose.rig, q / LOOP, act=act, upper=follow_ball)
    g.pose.turn(rz(180), Vector((0, APART, 0)))
    figure(f, g.pose)
    f.ball(carried(t) if t <= LOOP / 2 else swapped(carried(q)), RADIUS)


def back_to_back():
    a = Act({1: (0.2, 0), -1: (-0.2, 0)}, z=0.86, hip=(0, 0.03), lean=4)
    a.tracks["yaw"] = []
    for i in range(29):
        t = i * LOOP / 28
        k = turn_at(t)
        a.set("yaw", 34 * k, t)
        a.set("twist", 40 * k, t)
        for s in SIDES:
            a.set(f"spin{s}", 16 * k, t)
            a.set(f"heel{s}", max(0, -s * k) * 24, t)
    a.t = LOOP
    a.upper, a.decor = follow_ball, other_half
    return a.close()


register("medicine ball supine chest throw", supine_up(), lying, az=62, el=19)
register("medicine ball power drop", supine_dropped(), lying, az=66, el=17)
register("medicine ball incline chest pass", seated_trade(), lying, az=60, el=17)
register("medicine ball recline catch and pass", seated_trade(True), lying, az=60, el=17)
register("medicine ball supine overhead throw", situp_throw(), lying, loop=False, preview=0.86, az=62, el=17)
register("one-arm medicine ball supine overhead throw", one_arm_situp(), lying, loop=False, preview=0.86, side=1, az=62, el=17)
register("medicine ball seated overhead toss", overhead_toss(), lying, az=56, el=13)
register("medicine ball kneeling chest pass", kneel_and_fall(), lying, loop=False, preview=0.98, az=62, el=14)
register("medicine ball back-to-back pass", back_to_back(), az=52, el=20)
