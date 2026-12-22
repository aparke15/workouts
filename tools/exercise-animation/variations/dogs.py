"""Downward-dog transitions solved from wrist, hip and ankle distances."""
import math
from mathutils import Vector
from pose import Pose, lerp, rep
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, rz, stroke
from .inversions import sole_at
from .tabletop import palm


SPAN = 1.374
ARM = 0.597
UPPER = 0.32274
TRUNK = 0.567


def ankle(span, pitch):
    # Rolling over the toes changes ankle height and horizontal reach.
    lever = rx(pitch) @ Vector((0, -0.194, -0.09))
    return Vector((0, span - lever.y, -sole_at(pitch).z))


def apex(foot, length, forearms=False):
    """Find the hip where the legs and extended arms meet in inverted V."""
    height = 0.078 if forearms else 0.032
    base = Vector((0, 0, height))
    axis = foot - base
    extent = TRUNK + (UPPER if forearms else ARM) - 0.003
    along = (extent ** 2 + axis.length_squared - length ** 2) / (2 * axis.length)
    rise = math.sqrt(extent ** 2 - along ** 2)
    return base + axis.normalized() * along + X.cross(axis.normalized()) * rise


def supported(rig, hip, *, forearms=False, nod=4, reach=None):
    # Intersect the elbow/hand and hip arcs. The elbows keep the same
    # length as the shoulders glide above the hands on the way to plank.
    post = 0.078 if forearms else 0.032
    radius = reach or (UPPER if forearms else ARM)
    base = Vector((0, 0, post))
    to_hip = hip - base
    angle = math.atan2(to_hip.z, to_hip.y)
    cosine = (TRUNK ** 2 + to_hip.length_squared - radius ** 2) / (2 * TRUNK * to_hip.length)
    lean = 90 + math.degrees(angle - math.acos(min(1, cosine)))
    p = Pose(rig)
    p.turn(rx(lean))
    p.hips(hip)
    p.bend("head", rx(nod))
    for s in SIDES:
        if forearms:
            elbow = base + X * (s * 0.236)
            span = math.sqrt(p.length("forearm1", "hand1") ** 2 - 0.046 ** 2)
            wrist = elbow - Y * span - Z * 0.046
            palm(p, s, wrist, elbow - (p.head(f"arm{s}") + wrist) / 2, forearm_roll=s * 51)
        else:
            palm(p, s, (s * 0.244, 0, post), (s * 0.631, 1, 0.317), yaw=6 * s, forearm_roll=61 * s)
    return p


def lower(p, s, foot, pitch):
    p.leg(s, foot + X * (0.126 * s), (s * 0.117, -1, -0.634), rx(pitch) @ rz(-s * 9.17))


def rise(rig, t, *, dolphin=False):
    d = stroke(t, True)
    span = 0.995
    flat = ankle(span, 11)
    peak = apex(flat, 0.814, dolphin)
    hip = Vector((0, 0.556, 0.477)).lerp(peak, d)
    pitch = 76 - 65 * d
    p = supported(rig, hip, forearms=dolphin, nod=lerp(7, 4, d))
    for s in SIDES:
        lower(p, s, ankle(span, pitch), pitch)
    return Frame(p, hands=SIDES)


def pedal(rig, t):
    span = 1.228
    p = supported(rig, apex(ankle(span, 0), 0.814))
    for s in SIDES:
        wave = math.sin(t * math.tau) * s
        pitch = 17 + 28 * wave + 11 * wave ** 2
        lower(p, s, ankle(span, pitch), pitch)
    return Frame(p, hands=SIDES)


def transit(rig, shift=0, *, span=SPAN):
    down = ankle(span, 5)
    peak = apex(down, 0.826)
    start = math.atan2(peak.z - down.z, down.y - peak.y)
    pitch = 5 + 71 * shift
    foot = ankle(span, pitch)
    angle = lerp(start, math.radians(17.36), shift)
    hip = foot + Vector((0, -math.cos(angle), math.sin(angle))) * (0.826 + 0.003 * shift)
    p = supported(rig, hip, nod=6 - 11 * shift)
    for s in SIDES:
        lower(p, s, foot, pitch)
    return p


def plank(rig, t):
    return Frame(transit(rig, stroke(t)), hands=SIDES)


def leg_up(rig, t, *, kind):
    high = kind == "high"
    if high:
        lift, tuck = stroke(t, True), 0
    else:
        lift = rep(t, 0.018, 0.212, 0.796, 0.981)
        tuck = rep(t, 0.236, 0.456, 0.553, 0.779)
    moving = kind == "drive"
    span = SPAN if moving else 1.217
    p = transit(rig, tuck * (1 if moving else 0.164), span=span)
    # Use the original hip extension for the start of this arc. Measuring
    # it from the moving plank can reverse the swing as it passes 180°.
    base = transit(rig, span=span) if tuck else p
    p.bend("head", rx(18 * tuck))
    # Preserve foot orientation at lift-off. Bend the knee as the free leg
    # swings through, keeping the heel behind it and clear of the mat.
    for bone, degrees in (("thigh1", -76 if moving else -45), ("shin1", 84), ("foot1", 113)):
        raised = rx((91 if high else 79) * lift) @ base.delta[bone]
        if bone == "foot1":
            raised = raised @ rx(24 * lift)
        target = rx(degrees) @ (rz(-9.17) if bone == "foot1" else rz(0))
        if bone == "thigh1":
            direction = raised @ -Z
            angle = math.degrees(math.atan2(direction.y, -direction.z))
            p.delta[bone] = rx((degrees - angle) * tuck) @ raised
        else:
            p.delta[bone] = raised.to_quaternion().slerp(target.to_quaternion(), tuck).to_matrix()
    return Frame(p, hands=SIDES)


add("downward-facing dog", rise, loop=False, frames=85, az=114, el=12)
add("dolphin pose", rise, dolphin=True, loop=False, frames=80, az=62, el=15)
add("downward dog pedal", pedal, frames=85, az=118, el=17)
add("downward dog to plank", plank, frames=82, az=65, el=14)
add("three-legged downward dog", leg_up, kind="high", loop=False, frames=85, az=114, el=13)
add("downward dog knee tuck", leg_up, kind="tuck", frames=113, az=61, el=14)
add("downward dog to knee drive", leg_up, kind="drive", frames=113, az=68, el=18)
