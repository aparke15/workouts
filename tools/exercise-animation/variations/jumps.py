"""Take-offs, flight, and two-foot landings for the jumping guides."""
import math

from mathutils import Vector
from exercises import burpees
from exercises.conditioning import pump
from pose import Pose, ease, lerp, rep
from squats_pose import Foot, curve, hermite, trunk_lean

from . import add
from .common import Frame, SIDES, X, Y, Z, arm, rx, ry, rz
from .lunges import plant
from .squats import platform


def leap(rig, t, *, kind):
    """All key times in seconds. The knees and feet can tuck separately in flight."""
    box, turn = kind == "box", kind == "turn"
    star, tuck = kind == "star", kind == "tuck"
    broad = kind in ("broad", "burpee")
    combo = kind == "burpee"
    spin = 0
    if turn:
        spin = int(t * 2)
        t = t * 2 - spin
    time = t * (4.1 if box else 4.85 if combo else 1.9)
    if combo:
        if time < 2.5:
            return Frame(burpees.pose_at(rig, time / 4))
        time -= 2.15
    takeoff = 0.85
    land = 1.35 if not box else 1.30
    dt = land - takeoff
    u = max(0, min(1, (time - takeoff) / dt))
    floor = 0.389 if box else 0
    travel = 1.223 if broad else 0.613 if box else 0
    bottom = (0.43, 0.697 if tuck or star else 0.606)
    z0 = 0.985
    z1 = floor + (0.766 if box else 0.893)
    launch = (z1 - z0) / dt + 4.905 * dt
    impact = launch - 9.81 * dt
    if time < bottom[0]:
        height = lerp(0.904, bottom[1], ease((time - 0.018) / (bottom[0] - 0.018)))
    elif time < takeoff:
        height = hermite(bottom, (takeoff, z0), 0, launch, time)
    elif time < land:
        height = z0 + launch * dt * u - 4.905 * (dt * u) ** 2
    else:
        absorb = (land + 0.19, floor + (0.548 if box else 0.643))
        height = (hermite((land, z1), absorb, impact, 0, time) if time < absorb[0] else
                  lerp(absorb[1], floor + 0.904, ease((time - absorb[0]) / 0.347)))
    swing = curve([(0.034, 4), (0.43, 47), (0.842, -93), (1.067, -138 if turn else -106),
                   (land, -61), (land + 0.17, -49), (1.884, 4)], time)
    pitch = curve([(0.68, 0), (takeoff, 35), (1.075, 14), (land, 13), (land + 0.09, 0)], time)
    lean = curve([(0.02, 3), (0.438, 31 if not combo else 52), (takeoff, 13 if box or broad else 4),
                  (1.092, 21 if tuck or box else 7), (land, 17), (land + 0.18, 33), (1.878, 3)], time)
    back = curve([(0, -0.004), (0.43, 0.17), (takeoff, -0.169 if broad or box else -0.093),
                  (land, 0.152 if broad or box else -0.041), (land + 0.18, 0.193), (1.885, -0.004)], time)
    air = math.sin(math.pi * u)
    foot_y = -travel * ease(u) - (0.338 if tuck else 0.124 if box else 0) * air ** 2
    lift = floor * ease(u) + (0.688 if tuck else 0.389 if box else 0.28) * air
    if tuck:
        lift += 0.123 * air ** 3
    if box:
        # Clear the edge before travelling horizontally over it.
        lift += 0.154 * math.sin(math.pi * min(1, u * 1.67)) ** 2
        foot_y = -travel * ease((u - 0.16) / 0.771)
    width = 0.109 + 0.499 * air ** 2 if star else 0.177
    shift = 0
    positions = {}
    for s in SIDES:
        positions[s] = Foot(rig, s, width, 9 if combo else 4).place(foot_y, lift, pitch)
    if star:
        for s, (ankle, shoe) in positions.items():
            positions[s] = ankle, ry(-s * 32 * air ** 2) @ shoe
    if combo:
        # Match the last planted crouch of the burpee, then release the wrists.
        weight = ease((time - 0.35) / 0.279)
        base = burpees.pose_at(rig, burpees.RISE)
        initial = (base.head("thigh1") + base.head("thigh-1")) / 2
        back = lerp(initial.y, back, weight)
        height = lerp(initial.z, height, weight)
        lean = lerp(72, lean, weight)
        for s in SIDES:
            target, shoe = positions[s]
            initial = base.delta[f"foot{s}"].to_quaternion()
            positions[s] = (base.head(f"foot{s}").lerp(target, weight),
                            initial.slerp(shoe.to_quaternion(), weight).to_matrix())
    if box and time > 1.92:
        down = ease((time - 2.156) / 0.802)
        back += travel * down
        height -= floor * ease((time - 2.319) / 0.776)
        lean += 15 * math.sin(math.pi * down)
        shift = 0.073 * math.sin(math.pi * down)
        for s in SIDES:
            start = 2.017 if s == -1 else 3.126
            a = ease((time - start) / 0.927)
            step = ease(a / 0.61)
            lift = floor * (1 - ease((a - 0.434) / 0.566)) + 0.118 * math.sin(a * math.pi)
            positions[s] = Foot(rig, s, width, 4).place(-travel * (1 - step), lift, 21 * math.sin(a * math.pi))
    p = Pose(rig)
    trunk_lean(p, lean)
    p.hips((shift, back - travel * u, height))
    # The burpee's crouch turns the knees out over the shoes. Bring them back
    # in during the stand instead of on the frame where the jump takes over.
    out = lerp(0.25, 0.064, weight) if combo else 0.064
    plant(p, positions, {s: (s * out, -1, 0) for s in SIDES})
    f = Frame(p)
    if box:
        platform(f, -travel - 0.056, floor, 0.696, 0.536)
    for s in SIDES:
        if star:
            out = rep(time, 0.69, 1.06, 1.108, 1.425)
            a = rx(-16 * (1 - out)) @ ry(-s * (1 + 134 * out))
            arm(p, s, a, a @ rx(-7))
        else:
            arm(p, s, rx(swing) @ ry(-s * 10), rx(swing - (23 if tuck else 12)) @ ry(-s * 7))
        if combo and weight < 1:
            for joint in ("arm", "forearm", "hand"):
                bone = f"{joint}{s}"
                start = base.delta[bone].to_quaternion()
                p.delta[bone] = start.slerp(p.delta[bone].to_quaternion(), weight).to_matrix()
    if turn:
        p.turn(rz(180 * (spin + ease(u) * (1 - 2 * spin))), Vector())
    return f


def jump_split(rig, t, *, upright=False):
    # One video includes both changes of lead so the loop meets the same stance.
    q = (t * 2 + (0.777 if upright else 0)) % 2
    side = 1 if q < 1 else -1
    v = q % 1
    u = max(0, min(1, (v - 0.295) / 0.417))
    air = math.sin(math.pi * u)
    sign = side * (1 - 2 * ease(u))
    h = curve([(0, 0.526), (0.295, 0.826), (0.712, 0.826), (1, 0.526)], v)
    h += 0.997 * u * (1 - u)
    p = Pose(rig)
    trunk_lean(p, 10 - 7 * air)
    p.hips((0, -0.053, h))
    feet = {}
    for s in SIDES:
        lead = s * sign
        pitch = 25 * (1 - lead) + 11 * air
        feet[s] = Foot(rig, s, 0.124, -4).place(-lead * 0.407, 0.171 * air, pitch)
        pump(p, s, -12 - 39 * lead)
    plant(p, feet, {s: (s * 0.11, -1, -0.22) for s in SIDES})
    return Frame(p)


add("broad jump", leap, kind="broad", loop=False, preview=0.57, frames=38, az=62, el=13)
add("burpee broad jump", leap, kind="burpee", loop=False, preview=0.67, frames=97, az=61, el=16)
add("box jump", leap, kind="box", loop=False, preview=0.29, frames=82, az=61, el=15)
add("star jump", leap, kind="star", frames=38, az=25, el=13)
add("tuck jump", leap, kind="tuck", frames=38, az=46, el=14)
add("squat jumps 180", leap, kind="turn", frames=76, az=47, el=13)
add("jump lunges", jump_split, frames=44, az=54, el=12)
add("plyo lunge", jump_split, upright=True, frames=48, az=54, el=12)
