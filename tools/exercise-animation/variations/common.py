"""Body positions and grip conventions shared across movement families."""
import math

from mathutils import Vector
from grips import arm_arc
from pose import IDENTITY, Pose, ease, rep, rotation
from .scene import Frame, Pin, SIDES, X, Y, Z


def rx(a):
    return rotation("X", a)


def ry(a):
    return rotation("Y", a)


def rz(a):
    return rotation("Z", a)


def stroke(t, hold=False):
    return ease((t - 0.05) / 0.56) if hold else rep(t, 0.035, 0.415, 0.505, 0.965)


def hinge(rig, angle, hips=(0, 0.245, 0.843), width=0.155, feet=0):
    pose = Pose(rig)
    pose.turn(rx(angle))
    pose.hips(hips)
    for s in SIDES:
        pose.leg(s, (s * width, feet, 0.09), (s * 0.24, -1, 0), rz(s * 7))
    return pose


def sit(rig, lean=0, wide=0.185, height=0.567, foot=0.47, bench=True):
    pose = Pose(rig)
    pose.turn(rx(lean))
    pose.hips((0, 0, height))
    for s in SIDES:
        pose.leg(s, (s * wide, -foot, 0.09), (s * (wide - 0.085), -0.56, 1), rz(s * 8))
    frame = Frame(pose)
    if bench:
        frame.bench((0, 0.405, 0))
    return frame


def arm(pose, s, upper, fore, twist=90, wrist=0):
    """Rotations of a straight-down upper arm and forearm, plus grip roll."""
    arm_arc(pose, s, upper, fore, fore @ rz(-s * twist) @ rx(wrist), twist)


def relaxed(pose, s, turn=IDENTITY, spread=8):
    arm(pose, s, turn @ ry(-s * spread), turn @ rx(-9) @ ry(-s * spread))


def straight_wrist(p, s, grip, pole, palm=None, **kwargs):
    """Aim the knuckles along the solved forearm as the grip travels around the body."""
    root = p.head(f"arm{s}")
    delta = Vector(grip) - root
    distance = delta.length
    axis = delta.normalized()
    normal = (Vector(pole) - axis * axis.dot(Vector(pole))).normalized()
    upper = p.length(f"arm{s}", f"forearm{s}")
    lower = p.length(f"forearm{s}", f"hand{s}") + (p.grip(s) - p.rest(f"hand{s}")).length
    along = (upper ** 2 - lower ** 2 + distance ** 2) / (2 * distance)
    elbow = root + axis * along + normal * math.sqrt(max(0, upper ** 2 - along ** 2))
    if palm is None:
        palm = s * (elbow - root).cross(Vector(grip) - elbow)
    p.hold(s, grip, Vector(grip) - elbow, palm, pole, **kwargs)


def hanging_bell(frame, center, axis=X, radius=0.09):
    """A handle free to rotate in the fist. Gravity keeps the bell below it."""
    c = Vector(center)
    axis = Vector(axis).normalized()
    frame.tube(c - axis * 0.065, c + axis * 0.065, 0.015, "steel")
    for s in SIDES:
        start = c + s * axis * 0.065
        frame.tube(start, start + s * axis * 0.023 - Z * 0.033, 0.015, "steel")
        frame.tube(start + s * axis * 0.023 - Z * 0.033, c + s * axis * 0.044 - Z * 0.13, 0.015, "steel")
    frame.ball(c - Z * (0.098 + radius * 0.88), (radius, radius, 0.97 * radius), "rubber")
    frame.disc(c - Z * (0.098 + radius * 1.69), radius * 0.62, 0.015, axis=Z)


def pulley(frame, point, top=1.85):
    """Install the cable outlet and return its exposed end."""
    x, y, z = point
    frame.rail(x, y, max(z + 0.04, top))
    edge = -1 if y > 0 else 1
    frame.box((x, y + edge * 0.047, z), (0.078, 0.12, 0.12), "steel")
    frame.disc((x, y + edge * 0.10, z), 0.05, 0.042)
    return Vector((x, y + edge * 0.136, z))


def cable_handle(frame, source, grip, half=0.326, radius=0.015):
    frame.tube(grip - X * half, grip + X * half, radius, "chrome")
    frame.tube(source, grip, 0.006, "chrome")
    for s in SIDES:
        frame.disc(grip + X * (s * (half - 0.078)), 0.019, 0.14)


def connection(frame, start, end, radius=0.012):
    frame.tube(start, end, radius, "band")


def band_loop(frame, bone="thigh", along=0.72, radius=0.088, rolling=False):
    """Two elastic spans joined around the outer edges of the thighs."""
    points = []
    pose = frame.pose
    if rolling:
        # When one knee rises, the band rolls around both legs. At each
        # contact the unsupported span leaves tangentially to the thigh.
        centers = {}
        for s in SIDES:
            joint = f"{bone}{s}"
            rest = pose.bones[joint]
            centers[s] = pose.point(joint, rest.head_local.lerp(rest.tail_local, along))
        for s in SIDES:
            axis = (centers[s] - pose.head(f"{bone}{s}")).normalized()
            span = centers[s] - centers[-s]
            tangent = span.cross(axis).normalized()
            out = axis.cross(tangent)
            for i in range(5):
                a = math.pi * i / 4
                point = centers[s] + radius * (tangent * math.cos(a) + out * math.sin(a))
                point.z = max(0.013, point.z)
                points.append(point)
        for i in (0, 5):
            frame.cord(points[i:i+5], 0.013, "band")
            connection(frame, points[i + 4], points[(i + 5) % 10], 0.013)
        return
    for s in SIDES:
        joint = f"{bone}{s}"
        rest = pose.bones[joint]
        middle = rest.head_local.lerp(rest.tail_local, along)
        for k in range(7):
            angle = math.pi * k / 6
            point = middle + radius * (X * (s * math.sin(angle)) + Y * (s * math.cos(angle)))
            points.append(Pin(pose.point(joint, point), joint))
    for a, b in zip(points, points[1:] + points[:1]):
        connection(frame, a, b, 0.013)
