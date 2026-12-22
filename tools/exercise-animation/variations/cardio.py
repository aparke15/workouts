"""Cyclical conditioning. Sample the moving stations at the athlete's phase."""
import math

from mathutils import Vector
from exercises import elliptical, high_knees, jumping_jacks, stationary_bike, treadmill
from exercises.conditioning import opposite, pump, shoe, step
from pose import Pose, ease, lerp, periodic, rep

from . import add
from .common import arm, hinge, rx, ry, rz
from .scene import Frame, SIDES, X, Y, Z


def machine(rig, t, *, module):
    """The imported names use the same stations with their own target regions."""
    p = Pose(rig)
    parts = module.movement(p, t)
    f = Frame(p)
    for name, bone, world in parts:
        f.item(name, world.translation, world.to_3x3(), bone)
    return f


def uphill(rig, t):
    angle = -7
    bank = rx(angle)
    offset = Z * (0.931 * math.sin(math.radians(-angle)))
    p = Pose(rig)
    p.turn(rx(6))
    p.hips((0.018 * math.sin(math.tau * t), 0.021, 0.944 + 0.087 * math.sin(math.tau * t) ** 2))
    for s in SIDES:
        # Belt travel is exactly one cycle of the exported dash animation.
        phase = opposite(t, s)
        y = -0.351 + phase * treadmill.TRAVEL
        lift = 0
        pitch = 0
        if phase > 0.52:
            u = (phase - 0.52) / 0.48
            y -= treadmill.TRAVEL * ease(u)
            lift = 0.134 * math.sin(math.pi * u)
            pitch = 27 * math.sin(math.pi * u) ** 2
        step(p, s, 0.101, y, treadmill.DECK + lift, pitch)
        pump(p, s, -14 + 29 * math.cos(math.tau * phase))
    p.turn(bank, Vector((0, 0, 0)))
    p.root += offset
    f = Frame(p)
    f.item("running-deck", offset, bank)
    for s in SIDES:
        f.post((s * 0.292, -0.796, 0), 0.216, 0.082)
    return f


def air_bike(rig, t):
    p = Pose(rig)
    p.bend("spine", rx(22))
    p.delta["head"] = rx(7)
    p.hips((0, 0.09, 1.069))
    f = Frame(p)
    # Fan, axle and foot cranks rotate about parallel lateral axes.
    axle = Vector((0, stationary_bike.AXLE_Y, stationary_bike.AXLE_Z))
    hub = Vector((0, -0.693, 0.418))
    for y in (-0.808, 0.314):
        f.box((0, y, 0.033), (0.567, 0.086, 0.066), "frame")
    f.box((0, -0.245, 0.081), (0.072, 1.182, 0.069), "rubber")
    f.tube(axle, (0, 0.194, 0.931), 0.039, "steel")
    f.tube((0, 0.29, 0.079), axle, 0.036, "frame")
    f.tube((0, -0.812, 0.077), hub, 0.035)
    f.tube(axle, hub, 0.048, "frame")
    f.box((0, 0.209, 0.929), (0.198, 0.159, 0.051), "pad", rx(9))
    f.disc(hub, 0.312, 0.148, "pad")
    f.disc(hub, 0.055, 0.189, "chrome")
    f.disc(axle, 0.123, 0.112, "frame")
    for s in SIDES:
        edge = hub + X * (s * 0.081)
        f.ball(edge, (0.303, 0.303, 0.303), "frame", ry(90), "ring")
        for i in range(6):
            radial = rx(360 * t + i * 60) @ (Z * 0.28)
            f.tube(edge, edge + radial, 0.012, "steel")
        phase = math.tau * opposite(t, s)
        crank = axle + rx(phase * 180 / math.pi) @ (Z * stationary_bike.RADIUS)
        crank.x = s * 0.129
        f.tube(axle + X * (s * 0.071), crank - X * (s * 0.058), 0.015, "steel")
        f.tube(crank, crank - X * (s * 0.064), 0.015, "chrome")
        p.leg(s, crank + Vector((0, 0.115, 0.106)), (s * 0.035, -1, 0), shoe(s))
        f.item("cycle-pedal", crank, joint=f"foot{s}")
        # Link both levers to the same axle, a half turn out of phase.
        pivot = Vector((s * 0.261, -0.58, 0.564))
        angle = 6 + 13 * math.sin(phase)
        grip = pivot + rx(-angle) @ (Z * 0.821)
        p.hold(s, grip, (0, -1, -0.15), (-s, 0, 0), (s * 0.31, 1, -0.87))
        f.tube(hub, pivot, 0.028, "frame")
        f.tube(pivot, grip, 0.026, "steel")
        f.tube(grip - Z * 0.116, grip + Z * 0.09, 0.021, "rubber")
    return f


def jacks(rig, t, *, weighted=False):
    p = Pose(rig)
    jumping_jacks.movement(p, t)
    f = Frame(p)
    u = ease(min(t, 1 - t) * 2)
    for s in SIDES:
        if weighted:
            # Leave a bell of clearance overhead. The arc is narrower
            # than the empty-handed clap in the original jumping jack.
            p.elevate(16 * u)
            upper = rz(-s * 13 * math.sin(math.pi * u)) @ ry(-s * (8 + 154 * u))
            lower = ry(-s * (8 + 176 * u)) @ rx(-11)
            arm(p, s, upper, lower, 90)
            f.weight(s)
        else:
            turn = rz(s * lerp(-14.5, 88, u))
            arm(p, s, turn @ rx(-86), turn @ rz(-s * 4) @ rx(-90), 90)
    return f


def flick(rig, t):
    p = Pose(rig)
    # Recover the heel by closing the knee. The thigh remains almost vertical.
    p.hips((0.019 * math.cos(math.tau * t), 0, 0.902 + 0.039 * math.sin(math.tau * t) ** 2))
    for s in SIDES:
        phase = opposite(t, s)
        u = ease((phase - 0.209) / 0.294) - ease((phase - 0.503) / 0.288)
        pitch = 8 + 27 * math.sin(math.tau * phase) ** 2
        step(p, s, 0.094, u * 0.472, 0.658 * u, pitch + 89 * u, 2)
        pump(p, s, lerp(-38, 22, (1 + math.cos(math.tau * phase)) / 2))
    return Frame(p)


def ski(rig, t):
    u = rep(t, 0.032, 0.378, 0.436, 0.964)
    p = hinge(rig, 5 + 43 * u, (0, 0.049 + 0.186 * u, 0.905 - 0.176 * u))
    p.bend("spine", rx(13 * u))
    p.bend("head", rx(-13 * u))
    p.root.z += 0.032
    f = Frame(p)
    f.box((0, -0.161, 0.016), (0.743, 1.328, 0.032), "frame")
    f.post((0, -0.715, 0.025), 2.274, 0.093)
    f.disc((0, -0.684, 0.409), 0.255, 0.127, "frame")
    f.disc((0, -0.684, 0.409), 0.191, 0.135, "steel")
    for s in SIDES:
        socket = Vector((s * 0.308, -0.625, 2.294))
        f.tube((0, -0.715, 2.042), socket, 0.039)
        f.disc(socket, 0.061, 0.054)
        angle = lerp(-136, 37, u)
        arm(p, s, rx(angle) @ ry(-s * 6), rx(angle - 22 - 20 * math.sin(u * math.pi)) @ ry(-s * 4))
        f.tube(socket, f.handle(s), 0.006, "chrome")
        f.tube(f.grip(s) - X * 0.084, f.grip(s) + X * 0.084, 0.016, "rubber")
    return f


def ropes(rig, t, *, slam=False):
    u = rep(t, 0.031, 0.486, 0.55, 0.825) if slam else 0
    p = hinge(rig, lerp(34, 3, u) if slam else 22,
              (0, lerp(0.262, 0.039, u) if slam else 0.18, lerp(0.69, 0.897, u) if slam else 0.795),
              width=0.282)
    f = Frame(p)
    f.box((0, -2.185, 0.048), (0.523, 0.243, 0.096), "frame")
    f.disc((0, -2.129, 0.131), 0.071, 0.225, "steel")
    for s in SIDES:
        phase = t if slam else opposite(t, s)
        wave = u if slam else (1 + math.sin(math.tau * phase)) / 2
        upper = lerp(-4, -142 if slam else -50, wave)
        lower = lerp(-29, -157 if slam else -94, wave)
        arm(p, s, rx(upper) @ ry(-s * 7), rx(lower))
        grip = f.grip(s)
        # Propagate the hand impulse down the line with a decaying envelope.
        end = Vector((s * 0.072, -2.129, 0.131))
        knots = [f.handle(s)]
        for i in range(1, 18):
            w = i / 17
            point = grip.lerp(end, w)
            if slam:
                impulse = rep((phase - 0.263 * w) % 1, 0.031, 0.486, 0.55, 0.825)
                z = 0.061 + (1 - w) ** 1.5 * (0.063 + impulse * 1.837)
            else:
                z = 0.225 + (1 - w) * (0.336 + 0.381 * math.sin(math.tau * (phase - 1.45 * w)))
            z = lerp(z, end.z, w ** 5)
            point.z = lerp(point.z, z, ease(w * 3.0))
            knots.append(point)
        f.cord(knots)
    return f


add("treadmill running", machine, module=treadmill, frames=16, az=58, el=13)
add("elliptical trainer", machine, module=elliptical, frames=30, az=53, el=14)
add("incline treadmill walk", uphill, frames=29, az=63, el=12)
add("air bike", air_bike, frames=22, az=53, el=14)
add("knee drive", machine, module=high_knees, frames=28, az=53, el=14)
add("weighted jumping jacks", jacks, weighted=True, frames=29, az=31, el=12)
add("seal jacks", jacks, frames=25, az=36, el=18)
add("butt kickers", flick, frames=21, az=66, el=13)
add("heel flicks", flick, frames=19, az=115, el=13)
add("skierg", ski, frames=41, az=122, el=14)
add("battle ropes", ropes, frames=24, az=43, el=21)
add("battle rope double slam", ropes, slam=True, frames=38, az=49, el=15)
