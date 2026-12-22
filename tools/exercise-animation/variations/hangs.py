"""Straight-arm bar work. Pin the wrists and let the shoulders orbit the grips."""

import math
from mathutils import Vector

from pose import Pose, ease, lerp, rep
from pulls import grasp, reach
from pulls_props import BAR
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke


def suspended(rig, trunk, tilt, back, width=0.29, rings=False):
    p = Pose(rig)
    p.turn(rx(tilt))
    p.bend("spine", rx(trunk - tilt))
    pitch = math.degrees(math.asin(back / 0.685))

    def hand(s):
        return rx(pitch) @ ry(180) @ rz(s * 90 if rings else 0)

    # Derive the height from the straight arm length. The wrist turns about
    # the bar with the shoulder so that the fist never slides across it.
    wrist = Vector((width, 0, BAR)) - hand(1) @ (p.grip(1) - p.rest("hand1"))
    lateral = wrist.x - p.head("arm1").x
    z = wrist.z - math.sqrt(reach(p) ** 2 - lateral ** 2 - (wrist.y - back) ** 2)
    p.place("scapula1", p.rest("arm1"), (p.head("arm1").x, back, z))
    for s in SIDES:
        grasp(p, s, (s * width, 0, BAR), hand(s), (s, -0.4, -0.3))
    return p


def together(p, thigh, shin, foot):
    for s in SIDES:
        p.delta[f"thigh{s}"] = rx(thigh) @ ry(s * 3)
        p.delta[f"shin{s}"] = rx(shin) @ ry(s * 3)
        p.delta[f"foot{s}"] = rx(foot) @ rz(-s * 8)


def overhead(p, width=0.57):
    """Use an overhead mount to keep the swept profile of a lever unobstructed."""
    f = Frame(p)
    f.tube((-width, 0, BAR), (width, 0, BAR), 0.017, "chrome")
    for s in SIDES:
        x = s * (width - 0.025)
        f.post((x, 0, BAR - 0.019), 0.305, 0.039)
        f.box((x, 0, BAR + 0.286), (0.108, 0.223, 0.026), "steel")
    return f


def raise_legs(rig, t, *, mode, pause=False):
    a = rep(t, 0.03, 0.31, 0.626, 0.96) if pause else stroke(t)
    # Hip flexion leads the posterior pelvic tilt. Pikes add shoulder
    # extension and spinal flexion after the legs reach horizontal.
    curl = ease((a - 0.28) / 0.72)
    if mode in ("toes", "pike"):
        high = mode == "toes"
        p = suspended(rig, -4 - 36 * curl, -6 - 64 * curl, 0.057 + 0.217 * curl)
        leg = lerp(-6, -181.8 if high else -172, a)
        together(p, leg, leg + 2, leg + 24 + 24 * a)
        p.bend("head", rx(17 * curl))
    elif mode == "tuck":
        p = suspended(rig, -5 - 9 * curl, -6 - 41 * curl, 0.053 + 0.105 * a, 0.257)
        thigh = -6 - 119 * a - 14 * curl
        shin = thigh + 3 + 117 * ease(a / 0.78)
        together(p, thigh, shin, shin + 23)
        p.bend("head", rx(11 * curl))
    else:
        p = suspended(rig, -4 - 3 * a, -6 - 13 * curl, 0.051 + 0.117 * a, 0.26)
        leg = -6 - 85 * a
        together(p, leg, leg + 2, leg + 21 + 19 * a)
    return overhead(p)


def front(rig, t):
    a = rep(t, 0.04, 0.36, 0.62, 0.97)
    pitch = -4 - 86 * a
    p = suspended(rig, pitch, pitch, 0.055 + 0.354 * math.sin(a * math.pi / 2), 0.258)
    together(p, pitch, pitch, pitch + 23 + 19 * a)
    p.bend("head", rx(5 * a))
    return overhead(p)


def back(rig, t):
    # From inverted support, lower away from the bar as a single unit.
    # After the hold, bend the knees first to reduce the lever on the return.
    tuck = ease((t - 0.65) / 0.306)
    a = ease((t - 0.045) / 0.38) * (1 - ease((t - 0.718) / 0.279))
    pitch = -180 - 90 * a
    p = suspended(rig, pitch, pitch - 12 * tuck, 0.191 - 0.602 * a, 0.264)
    together(p, pitch - 87 * tuck, pitch + 25 * tuck, pitch + 44 + 12 * tuck)
    return overhead(p)


def ring(f, s, anchor, radius=0.114, *, yaw=90, lean=0):
    grip = f.grip(s)
    turn = rz(yaw) @ rx(lean)
    rise = turn @ Z * radius
    f.ball(grip + rise, radius, "steel", turn, "ring")
    f.tube(grip + 2 * rise, anchor, 0.014, "rope")


def settle(rig, t):
    a = 1 - stroke(t, True)
    p = suspended(rig, -2 - 2 * a, -3, 0.032 + 0.016 * a, 0.245, True)
    p.root.z += 0.168 * a
    together(p, -5, -2 + 8 * a, 23)
    f = Frame(p)
    for s in SIDES:
        grasp(p, s, (0.245 * s, 0, BAR), ry(180) @ rz(s * 90), (s * 0.48, -1, -0.44))
        ring(f, s, (s * 0.245, 0, BAR + 0.493))
    return f


add("hanging knee raise", raise_legs, mode="tuck", az=55, el=8)
add("hanging tuck hold", raise_legs, mode="tuck", pause=True, frames=96, until=0.62, az=48, el=9)
add("hanging l-sit", raise_legs, mode="level", pause=True, frames=101, until=0.62, az=52, el=10)
add("hanging pike", raise_legs, mode="pike", frames=88, az=56, el=7)
add("toes to bar", raise_legs, mode="toes", frames=92, az=71, el=6)
add("front lever", front, frames=108, until=0.61, az=117, el=9)
add("back lever", back, frames=105, until=0.64, az=123, el=16)
add("ring dead hang", settle, frames=71, loop=False, az=34, el=12)
