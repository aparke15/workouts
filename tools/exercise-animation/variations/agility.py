"""Multidirectional jumps, alternating bounds, and a plate-loaded sled."""
import math

from mathutils import Vector
from exercises.conditioning import pump
from pose import Pose, ease, lerp, rep
from squats_pose import Foot, curve, trunk_lean

from . import add
from .common import Frame, SIDES, X, Y, Z, arm, rx, ry, rz
from .lunges import plant


def compass(rig, t):
    p = Pose(rig)
    f = Frame(p)
    hops = [Vector(), -0.383 * Y, Vector(), 0.351 * X, Vector(), 0.383 * Y, Vector(), -0.351 * X, Vector()]
    phase = (8 * t) % 8
    k = int(phase)
    u = max(0, min(1, (phase - k - 0.23) / 0.54))
    spring = math.sin(u * math.pi)
    height = 0.777 + rep(phase - k, 0, 0.23, 0.77, 1) * 0.146 + 0.433 * u * (1 - u)
    trunk_lean(p, 17 - 13 * spring)
    root = hops[k].lerp(hops[k + 1], ease((phase - k - 0.116) / 0.77))
    p.hips(root + Vector((0, 0.056 - 0.122 * spring, height)))
    ankle = hops[k].lerp(hops[k + 1], ease(u))
    feet = {}
    for s in SIDES:
        foot = Foot(rig, s, 0.128, -3)
        a, shoe = foot.place(0, 0.108 * spring, (height - 0.777) * 83)
        feet[s] = a + ankle, shoe
        pump(p, s, 41 * spring - 31)
    plant(p, feet)
    for spot in [hops[k] for k in (0, 1, 3, 5, 7)]:
        f.disc(spot - 0.059 * Y, 0.038, 0.002, "steel", Z)
    return f


def skaters(rig, t):
    p = Pose(rig)
    phase = (2 * t) % 2
    stance = 1 if phase < 1 else -1
    u = phase % 1
    flight = min(1, max(0, (u - 0.248) / 0.49))
    air = math.sin(flight * math.pi)
    sign = stance * (1 - 2 * ease((u - 0.091) / 0.805))
    height = 0.646 + 0.178 * rep(u, 0.025, 0.248, 0.738, 0.974) + 0.737 * flight * (1 - flight)
    trunk_lean(p, 41 - 21 * air)
    p.bend("spine", rz(19 * sign))
    p.hips((0.415 * sign, 0.178 - 0.189 * air, height))
    feet = {}
    for s in SIDES:
        u = flight if s == stance else 1 - flight
        trail = ease(u)
        x = s * lerp(0.543, -0.36, trail)
        foot = Foot(rig, s, x * s, -3)
        feet[s] = foot.place(0.431 * trail, 0.169 * air + 0.103 * trail, 54 * trail + 19 * air)
        pump(p, s, -12 - 62 * s * sign)
    plant(p, feet, {s: (0.17 * s, -1, -0.39) for s in SIDES})
    return Frame(p)


def bounds(rig, t):
    """Three long strides. Stance is fixed until push-off, then the heel recovers."""
    p = Pose(rig)
    phase = 3 * t
    k = min(int(phase), 2)
    u = phase - k
    s = 1 if k % 2 == 0 else -1
    step = 1.056
    air = max(0, min(1, (u - 0.205) / 0.632))
    extension = rep(u, 0, 0.205, 0.837, 1)
    height = 0.806 + 0.164 * extension + 0.871 * air * (1 - air)
    p.turn(rx(11 - 6 * extension))
    p.hips((s * 0.031 * math.cos(math.pi * u), -step * phase, height))
    feet = {}
    for leg in SIDES:
        incoming = leg != s
        q = u + int(incoming)
        stride = ease((q - 0.209) / 1.614)
        y = -step * (k - int(incoming) + 2 * stride)
        # Recovery accelerates into a knee drive on the second flight.
        y -= 0.315 * rep(q, 0.94, 1.373, 1.453, 1.832)
        lift = curve([(0.205, 0), (0.603, 0.331), (1.076, 0.436), (1.488, 0.593), (1.837, 0)], q)
        pitch = curve([(0, 6), (0.207, 45), (0.751, 64), (1.437, 3), (1.834, 0), (2, 6)], q)
        feet[leg] = Foot(rig, leg, 0.107, -7).place(y, lift, pitch)
        pump(p, leg, -13 + 53 * math.sin(math.pi * q))
    plant(p, feet)
    return Frame(p)


add("compass jump", compass, az=34, el=31, frames=96)
add("skaters", skaters, az=23, el=17, frames=34)
add("bounds", bounds, az=51, el=13, frames=42, loop=False, preview=0.5)


def sled(f, y, push=False):
    """Rear uprights ride on the same runners as the loaded tray."""
    for s in SIDES:
        x = 0.324 * s
        f.box((x, y - 0.282, 0.031), (0.08, 0.807, 0.062), "rubber")
        f.tube((x, y - 0.673, 0.031), (x, y - 0.763, 0.082), 0.03, "frame")
        if push:
            f.tube((x, y, 0.026), (x, y, 1.11), 0.028, "frame")
            f.tube((x, y, 0.794), (x, y, 1.109), 0.029, "rubber")
    f.box((0, y - 0.289, 0.084), (0.688, 0.629, 0.059), "frame")
    f.tube((0, y - 0.302, 0.086), (0, y - 0.302, 0.466), 0.031, "chrome")
    for i in range(3):
        f.disc((0, y - 0.302, 0.144 + i * 0.061), 0.213, 0.056, "rubber", Z)


def shove(rig, t):
    # Two strides per side with a short double-support phase at each exchange.
    q = 4 * (t + 0.369 * math.sin(math.pi * t) / math.pi)
    path = 0.365
    y = -path * q
    p = Pose(rig)
    trunk_lean(p, 41 - 3 * ease((t - 0.835) / 0.165), gaze=0.48)
    p.hips((0.034 * math.sin(math.pi * q), y, 0.814 - 0.023 * math.cos(2 * math.pi * q)))
    f = Frame(p)
    feet = {}
    for s in SIDES:
        phase = (q + (0 if s == 1 else 1)) % 2
        fixed = -path * (q - phase) - 0.231
        swing = ease((phase - 1.038) / 0.928)
        height = 0.139 * math.sin(math.pi * swing)
        pitch = curve([(0, 13), (0.31, 6), (1, 45), (1.261, 53), (1.921, 13)], phase)
        feet[s] = Foot(rig, s, 0.139, -6).place(fixed - 2 * path * swing, height, pitch)
    plant(p, feet)
    rail = y - 0.959
    sled(f, rail, True)
    for s in SIDES:
        p.hold(s, (s * 0.324, rail, 0.983), (0, -1, -0.25), -s * X, (s * 0.73, 0.4, -1))
    return f


def drag(rig, t):
    """The grip-to-hitch distance stays constant on both pull and reset."""
    p = Pose(rig)
    f = Frame(p)
    pull = ease((t - 0.06) / 0.311)
    reset = ease((t - 0.511) / 0.461)
    c = pull - reset
    trunk_lean(p, 25)
    p.hips((0, 0.163, 0.826))
    y0 = p.head("arm1").y
    z0 = p.head("arm1").z

    def path(u):
        x, y, z = 0.241 + u * 0.046, y0 - 0.518 + u * 0.491, z0 - 0.415 + u * 0.133
        outlet = y - math.sqrt(1.238 ** 2 - (z - 0.123) ** 2 - (x - 0.098) ** 2)
        return Vector((x, y, z)), outlet

    grip, cord = path(c)
    travel = path(1)[1] - cord if t >= 0.511 else 0
    p.root.y += travel
    for s in SIDES:
        beat = (t - (0.479 if s == 1 else 0.589)) / 0.133
        step = (ease(beat) + ease(beat - 1.9)) / 2
        y = (path(1)[1] - path(0)[1]) * step
        p.leg(s, (s * 0.158, y, 0.09 + 0.074 * abs(math.sin(step * math.tau))), (s * 0.21, -1, 0), rz(s * 4))
        pt = Vector((s * grip.x, grip.y + travel, grip.z))
        p.hold(s, pt, (0, -1, -0.43), (-s, 0, 0), (s * 0.41, 1, -0.035))
        f.tube(pt - 0.078 * Z, pt + 0.078 * Z, 0.018, "rubber")
        f.tube((s * 0.098, cord + travel, 0.123), f.handle(s), 0.013, "band")
    sled(f, cord + travel)
    return f


add("sled push", shove, loop=False, preview=0.5, frames=68, az=66, el=16)
add("sled row", drag, loop=False, preview=0.4, frames=82, az=121, el=18)
