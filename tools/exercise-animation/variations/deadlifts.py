"""Floor pulls with implement-specific grip heights and knee clearance."""
import math

from mathutils import Vector
from pose import Pose, ease, lerp, rep
from squats_pose import curve, foot_direction, trunk_lean

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz
from .squats import platform


def straight_grip(p, s, x, y, palm=Y, direction=-Z, reach=0.599):
    """Solve the hand's height, keeping the wrist on the given vertical line."""
    hand = p.hand_rotation(s, direction, palm)
    wrist = hand @ (p.grip(s) - p.rest(f"hand{s}"))
    arm = p.head(f"arm{s}")
    dx, dy = x - wrist.x - arm.x, y - wrist.y - arm.y
    drop = math.sqrt(reach ** 2 - dx ** 2 - dy ** 2)
    return Vector((x, y, arm.z - drop + wrist.z))


def trap_bar(f):
    """Raised parallel handles leave room for the knees inside the hexagon."""
    grip = f.grip(1)
    center = Vector((0, grip.y, grip.z - 0.078))
    for s in SIDES:
        handle = f.grip(s)
        f.tube(handle - Y * 0.091, handle + Y * 0.091, 0.016, "chrome")
        edge = center + X * (s * 0.477)
        for sign in SIDES:
            vertex = center + X * (s * 0.266) + Y * (sign * 0.343)
            f.tube(vertex, edge, 0.022)
            f.tube(vertex, center + Y * (sign * 0.343), 0.022)
            f.tube(handle + Y * (sign * 0.091), edge + Y * (sign * 0.076) - X * (s * 0.046), 0.018)
        f.tube(edge, edge + X * (s * 0.348), 0.025, "chrome")
        f.disc(edge + X * (s * 0.176), 0.205, 0.077)
        f.disc(edge + X * (s * 0.218), 0.057, 0.009, "steel")


def deadlift(rig, t, *, tool="bar", deficit=False, pause=False, sumo=False, high=False, stiff=False, rack=False):
    effort = rep(t, 0.064, 0.421, 0.528, 0.939)
    if pause:
        effort = curve([(0.04, 0), (0.215, 0.323), (0.41, 0.323), (0.623, 1), (0.693, 1), (0.973, 0)], t)
    if high:
        effort = rep(t, 0.048, 0.34, 0.638, 0.956)
    bell, pair, hexagon = tool == "bell", tool == "pair", tool == "hex"
    p = Pose(rig)
    f = Frame(p)
    floor = 0.066 if deficit else 0
    if deficit:
        platform(f, -0.053, floor, 0.62, 0.448)
    plate = 0.443 if rack else 0.283 if hexagon else 0.302 if bell else 0.074 if pair else 0.205
    stance = 0.36 if sumo else 0.23 if bell else 0.138
    yaw = 31 if sumo else 12 if bell else 4
    grip = 0.047 if bell else 0.332 if hexagon else 0.319 if pair else 0.193 if sumo else 0.265
    start = 89 if stiff else 51 if rack else 51 if sumo else 57 if hexagon else 68 if pair else 64
    shift = 0.272 if stiff or sumo else 0.29 if rack else 0.316
    path = -0.048 if pair or hexagon or bell else -0.121
    neutral = pair or hexagon
    palm = -X if neutral else Y

    # Find the hip height at which the plates (or the kettlebell base)
    # just touch the floor, accounting for both the stance and the grip.
    trunk_lean(p, start)
    p.hips((0, shift, 0))
    low = plate - straight_grip(p, 1, grip, path, palm).z
    d = 1 - effort
    lean = start * (1 - effort ** (1.03 if stiff else 1.6))
    p = Pose(rig)
    f.pose = p
    trunk_lean(p, lean, gaze=0.252)
    back = lerp(0, shift, math.sin(d * math.pi / 2))
    top = floor + min(0.911, 0.09 + math.sqrt(0.829 ** 2 - (stance - 0.085) ** 2))
    h = lerp(top, low, d ** (1.78 if stiff else 1.34))
    h = min(h, floor + 0.09 + math.sqrt(0.829 ** 2 - (stance - 0.085) ** 2 - back ** 2))
    p.hips((0, back, h))
    for s in SIDES:
        p.leg(s, (s * stance, 0, floor + 0.09), foot_direction(s, yaw), rz(s * yaw))
    pull = rep(t, 0.275, 0.474, 0.513, 0.707) if high else 0
    y = lerp(path, -0.046 if neutral else -0.153 if bell else -0.134, ease((effort - 0.36) / 0.64))
    if not (sumo or neutral or bell):
        # Draw the shaft in as soon as the knees clear its path.
        y = min(y, p.head("shin1").y - 0.093 + 0.12 * (1 - ease(effort / 0.39)))
    if high:
        y -= 0.09 * pull
    for s in SIDES:
        palm = -s * X if neutral else Y
        pt = straight_grip(p, s, s * grip, y, palm)
        pt.z = lerp(pt.z, p.head(f"arm{s}").z - 0.083, pull)
        p.hold(s, pt, -Z, palm, (s * (0.41 + 2 * pull), 1 - 1.08 * pull, 1.41 * pull), pronated=not (neutral or high),
               unwind=(0.35, 0.8) if high else (0, 0.18))
        if pair:
            f.item("dumbbell", pt, rz(90), f"hand{s}")
    center = (f.grip(1) + f.grip(-1)) / 2
    if bell:
        f.item("kettlebell", center, rx(0), "hand1")
    elif hexagon:
        trap_bar(f)
    elif not pair:
        f.bar(center)
    if rack:
        for s in SIDES:
            f.rail(s * 0.542, -0.417, 1.116, 0.865)
            f.box((s * 0.542, -0.169, plate - 0.043), (0.063, 0.496, 0.056), "steel")
            f.box((s * 0.542, 0.061, plate - 0.011), (0.062, 0.04, 0.09), "rubber")
    return f


add("pause deadlift", deadlift, pause=True, frames=97, az=116, el=13)
add("deficit deadlift", deadlift, deficit=True, frames=83, az=119, el=12)
add("sumo deadlift", deadlift, sumo=True, frames=78, az=41, el=17)
add("stiff leg deadlift", deadlift, stiff=True, frames=79, az=116, el=13)
add("rack pull", deadlift, rack=True, az=118, el=18)
add("dumbbell deadlift", deadlift, tool="pair", frames=76, az=115, el=14)
add("hex bar deadlift", deadlift, tool="hex", frames=78, az=56, el=23)
add("kettlebell deadlift", deadlift, tool="bell", az=42, el=15)
add("kettlebell sumo deadlift", deadlift, tool="bell", sumo=True, az=39, el=16)
add("kettlebell sumo high pull", deadlift, tool="bell", sumo=True, high=True, az=33, el=15, frames=53)
