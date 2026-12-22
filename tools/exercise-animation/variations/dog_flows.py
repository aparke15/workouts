"""Weight transfers through plank, a low lunge and alternating hand steps."""
import math

from mathutils import Matrix, Vector
from pose import Pose, ease, lerp, twist_angle

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, rz
from .dogs import ARM, SPAN, ankle, leg_up, lower, supported, transit
from .forward_folds import fold
from .inversions import sole_at
from .tabletop import palm


def upward(rig, t):
    u = 2 * min(t, 1 - t)
    if u <= 0.46:
        return Frame(transit(rig, ease(u / 0.46)), hands=SIDES)
    d = ease((u - 0.46) / 0.442)
    pitch = lerp(76, 146.5, d)
    foot = ankle(SPAN, pitch)
    a = math.radians(lerp(17.36, 9.4, d))
    hip = foot + Vector((0, -math.cos(a), math.sin(a))) * 0.829
    p = supported(rig, hip, nod=-5 - 19 * d)
    # Let the pelvis follow the legs as the thorax rises. Solve the chest
    # angle from the new lumbar pivot, still bearing weight on both hands.
    arch = 26 * d
    p.turn(rx(arch), hip)
    pivot = p.head("spine") - 0.032 * Z
    lean = math.atan2(pivot.z, pivot.y) - math.acos(
        (pivot.length_squared + 0.46 ** 2 - ARM ** 2) / (2 * pivot.length * 0.46))
    p.bend("spine", rx(90 + math.degrees(lean)) @ p.delta["spine"].transposed())
    for s in SIDES:
        lower(p, s, foot, pitch)
        palm(p, s, (s * 0.244, 0, 0.032), (s * 0.631, 1, 0.317), yaw=6 * s, forearm_roll=61 * s)
    return Frame(p, hands=SIDES)


def lunge(rig, t):
    u = 2 * min(t, 1 - t)
    drive = 0.467
    if u <= drive:
        return leg_up(rig, 0.456 * u / drive, kind="drive")
    base = leg_up(rig, 0.456, kind="drive").pose
    step = ease((u - drive) / 0.189)
    down = ease((u - 0.615) / 0.15)
    lift = ease((u - 0.741) / 0.196)
    hip = (base.head("thigh1") + base.head("thigh-1")) / 2
    hip = hip.lerp(Vector((0, 0.575, 0.245)), down)
    p = supported(rig, hip, nod=(13 - 21 * down) * (1 - lift))
    p.turn(rx(-math.degrees(p.delta["spine"].to_euler().x) * lift), hip)
    p.bend("spine", rz(-7 * math.sin(math.pi * lift)))
    lower(p, -1, ankle(SPAN, 76), 76)
    # Unfold the leading shin under the rib cage, then bring the rear
    # knee to the mat while the foot stays between the hands.
    reach = ease((u - drive - 0.072) / 0.117)
    roll = ease((u - drive) / 0.119)
    pitch = 113 * (1 - roll)
    tip = base.head("foot1").lerp(Vector((0.127, 0.239, 0.09)), reach)
    tip.z = -sole_at(pitch).z + (base.head("foot1").z + sole_at(113).z) * (1 - roll) + 0.041 * step * (1 - reach)
    pole = base.head("shin1") - (base.head("thigh1") + base.head("foot1")) / 2
    knee = pole.normalized().lerp(Vector((0.092, -1, 0.219)), step)
    knee.x += (0.221 - 0.061 * down) * ease((u - 0.53) / 0.105) * (1 - 0.41 * lift - 0.59 * lift ** 2)
    p.leg(1, tip, knee, rx(pitch) @ rz(-9.17))
    # The knee drive swings the leg without solving the knee. Both bones
    # reach this pose on the same line but with a different roll, so carry the
    # difference over and release it as the foot travels to the mat.
    settle = 1 - ease((u - drive) / 0.23)
    if settle:
        start = leg_up(rig, 0.456, kind="drive").pose
        start.leg(1, base.head("foot1"), pole)
        for bone, end in (("thigh1", "shin1"), ("shin1", "foot1")):
            axis = (p.rest(end) - p.rest(bone)).normalized()
            roll = twist_angle(start.delta[bone].transposed() @ base.delta[bone], axis)
            roll = math.remainder(roll, math.tau)
            p.delta[bone] = p.delta[bone] @ Matrix.Rotation(roll * settle, 3, axis)
    for s in SIDES:
        sh = p.head(f"arm{s}")
        outside = ease((u - 0.511) / 0.079) * (1 - lift)
        start = Vector((s * 0.244, 0, 0.032))
        wrist = start.lerp(sh + Vector((0.044 * s, -0.173, -0.537)), lift)
        wrist.x += 0.132 * s * math.sin(math.pi * lift)
        wrist.z += 0.117 * math.sin(math.pi * lift)
        if (wrist - sh).length > 0.598:
            wrist = sh + (wrist - sh).normalized() * 0.598
        turn = rz(s * 6 * (1 - lift)) @ rx(4 + 75 * lift)
        inward = (turn @ -Z).lerp(-s * X, lift)
        p.hold(s, None, turn @ -Y, inward, (s * (0.631 + 4.2 * outside), 1, 0.317),
               wrist=wrist, forearm_roll=s * 61)
    return Frame(p, hands=SIDES)


def hand_step(u, s):
    # Eight alternating plants. The first and last steps close the
    # stagger, so each hand travels the same distance in four strides.
    progress, height = 0, 0
    for i in range(0 if s == 1 else 1, 8, 2):
        step = ease(u * 8 - i)
        progress += step * (1 if i in (0, 7) else 2) / 7
        height += math.sin(step * math.pi) * 0.078
    return progress, height


def walk(rig, t):
    u = 2 * min(t, 1 - t)
    if u < 0.316:
        return fold(rig, 0.61 * u / 0.316)
    start = fold(rig, 1).pose
    hands = {s: hand_step((u - 0.316) / 0.638, s) for s in SIDES}
    d = sum(progress for progress, _ in hands.values()) / 2
    pitch = 76 * d
    foot = ankle(-0.194, pitch)
    angle = math.radians(lerp(102.195, 17.36, d))
    hip = foot + Vector((0, -math.cos(angle), math.sin(angle))) * lerp(0.82, 0.829, d)
    bend = 22 * (1 - ease(d / 0.359))
    axis = Z * 0.107 + rx(bend) @ Z * 0.46
    initial = start.head("hand1")
    release = ease(d / 0.288)
    start_reach = (initial - start.head("arm1")).length
    reach = lerp(start_reach, ARM, release)
    wrists, leans = {}, []
    # Measure from where each palm meets the mat, even while it is in the air,
    # so lifting a hand never pushes the shoulders back.
    for s, (progress, height) in hands.items():
        wrist = start.head(f"hand{s}").lerp(Vector((s * 0.244, -SPAN - 0.194, 0.032)), progress)
        wrists[s] = wrist + Z * height
        offset = hip - wrist + X * wrist.x
        arm2 = reach ** 2 - (wrist.x - s * 0.236) ** 2
        cosine = (axis.length_squared + offset.length_squared - arm2) / (2 * axis.length * offset.length)
        leans.append(math.atan2(offset.z, offset.y) - math.acos(min(1, cosine)))
    # Pick the shallower of the two allowable shoulder heights, rounded where
    # the support changes hands. Neither palm can slide as the shoulders pass.
    a, b = leans
    width = 0.07 * ease(d / 0.12) * ease((1 - d) / 0.12)
    lean = (a + b + math.sqrt((a - b) ** 2 + width ** 2)) / 2
    p = Pose(rig)
    p.turn(rx(90 + math.degrees(lean + math.atan2(axis.y, axis.z))))
    p.hips(hip)
    p.bend("spine", rx(bend))
    p.bend("head", rx(17 - 22 * d))
    for s in SIDES:
        tip = foot + X * (s * lerp(0.131, 0.126, d))
        p.leg(s, tip, (s * (0.257 - 0.14 * d), -1, -0.634 * d), rx(pitch) @ rz(-s * (9 + 0.17 * d)))
        turn = rz(s * 6 * hands[s][0]) @ rx(4 * hands[s][0])
        p.hold(s, None, turn @ -Y, turn @ -Z, (s * 0.62, 1, 0.12 + 0.197 * d),
               wrist=wrists[s], forearm_roll=s * (62 - d))
    return Frame(p, hands=SIDES)


add("downward dog to upward dog", upward, frames=111, az=63, el=15)
add("downward dog to low lunge", lunge, frames=162, az=113, el=15, side=1)
add("inchworm", walk, frames=183, az=115, el=13)


def crow(rig, t):
    lean = ease((t - 0.038) / 0.435)
    high = ease((t - 0.167) / 0.483)
    p = Pose(rig)
    p.turn(rx(74 + 25 * lean + 7 * high))
    p.bend("spine", rx(8))
    p.bend("head", rx(-18 - 19 * lean))
    p.hips((0, 0.546 - 0.207 * lean - 0.08 * high, 0.431 + 0.119 * lean + 0.094 * high))
    for s in SIDES:
        palm(p, s, (0.218 * s, 0, 0.032), (s * 0.043, 1, 0.12),
             yaw=s * 9, forearm_roll=s * 53)
        # Transfer the weight to the hands before the second foot leaves
        # the mat. Bring both heels together behind the bent elbows.
        lift = ease((t - (0.363 if s == 1 else 0.483)) / 0.223)
        pitch = 19 + 62 * lean + 30 * lift
        foot = ankle(0.314, pitch) + X * (0.076 * s)
        foot = foot.lerp(Vector((0.076 * s, 0.313, 0.369)), lift)
        knee = (s * (0.754 + 0.069 * lean - 0.081 * lift), -1, 0.145 - 0.079 * lift)
        p.leg(s, foot, knee, rx(pitch) @ rz(-s * 9.17))
    return Frame(p, hands=SIDES)


add("crow pose", crow, loop=False, frames=97, az=67, el=15)
