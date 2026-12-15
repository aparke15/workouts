"""Shared posing for the squat, lunge and step-up batch.

Feet are planted first. The hips then go wherever the lifter and the load
balance over the feet, so the trunk lean is the only thing each squat chooses.
"""

import math

from mathutils import Vector

from pose import Pose, about, rotation, solve, toe, transform

SIDES = (-1, 1)
SOLE = 0.09  # ankle joint above the sole
SHOE_YAW = math.degrees(0.16)  # the rig's shoes already point this far out
MIDFOOT = -0.056  # sole centre ahead of the ankle, along the shoe
STANDING = 0.906  # hip joint height with the knees just short of locked
LEG = 0.828  # longest hip to ankle distance used, also just short of locked
BODY = 75.0  # kg, only the ratio to the load matters

# Segment mass fractions and centres (Winter, Biomechanics and Motor Control of
# Human Movement), as pairs of joints and the distance along them.
SEGMENTS = [("arm", "forearm", 0.028, 0.44), ("forearm", "hand", 0.022, 0.6),
            ("thigh", "shin", 0.1, 0.43), ("shin", "foot", 0.0465, 0.43)]
TRUNK = [("pelvis", (0, 0, 0.95), 0.142), ("spine", (0, 0, 1.3), 0.355), ("head", (0, 0, 1.7), 0.081)]


def balance(pose, loads=()):
    """Centre of mass of the lifter plus `(kg, point)` loads."""
    parts = [(m * BODY, pose.point(bone, Vector(p))) for bone, p, m in TRUNK]
    for side in SIDES:
        for a, b, mass, along in SEGMENTS:
            parts.append((mass * BODY, pose.head(f"{a}{side}").lerp(pose.head(f"{b}{side}"), along)))
        ankle = pose.head(f"foot{side}")
        parts.append((0.0145 * BODY, ankle + pose.delta[f"foot{side}"] @ Vector((0, MIDFOOT, -0.05))))
    parts += list(loads)
    total = sum(mass for mass, _ in parts)
    return sum((point * mass for mass, point in parts), Vector()) / total


def foot_direction(side, toe_out):
    angle = math.radians(toe_out + SHOE_YAW)
    return Vector((side * math.sin(angle), -math.cos(angle), 0))


def trunk_lean(pose, lean, spine=0, gaze=0.35):
    """Hinge the whole trunk forward, straighten the chest, and keep the eyes ahead."""
    pose.turn(rotation("X", lean))
    pose.bend("spine", rotation("X", spine))
    pose.bend("head", rotation("X", -gaze * (lean + spine)))


def balanced(build, loads, target, low, high):
    """The pose from `build(y)` whose centre of mass sits over `target` (world Y)."""
    def error(y):
        pose = build(y)
        return balance(pose, loads(pose) if loads else ()).y - target

    if (error(low) < 0) == (error(high) < 0):
        return build(low if abs(error(low)) < abs(error(high)) else high)
    return build(solve(error, low, high, 24))


def squat(rig, height, lean, arms, stance=0.2, toe_out=12, loads=None):
    """A balanced bilateral squat with both feet flat.

    `arms(pose)` places the arms on every candidate and `loads(pose)` weighs
    what they carry.
    """
    def build(back):
        pose = Pose(rig)
        trunk_lean(pose, lean)
        pose.hips((0, back, height))
        for side in SIDES:
            pose.leg(side, (side * stance, 0, SOLE), foot_direction(side, toe_out),
                     rotation("Z", side * toe_out))
        arms(pose)
        return pose

    # The hips can never be further from the ankles than the legs are long.
    reach = math.sqrt(max(0, LEG ** 2 - (height - SOLE) ** 2 - (stance - 0.085) ** 2))
    midfoot = -foot_direction(1, toe_out).y * MIDFOOT
    return balanced(build, loads, midfoot, max(-0.12, -reach), min(0.4, reach))


def hang(pose, side, out=0.075):
    """A straight arm hanging from the shoulder, palm in. Returns the dumbbell's placement."""
    drop = math.sqrt(0.665 ** 2 - (out - 0.075) ** 2)
    grip = pose.head(f"arm{side}") + Vector((side * out, 0, -drop))
    pose.hold(side, grip, (0, 0, -1), (-side, 0, 0), (side * 0.2, 1, 0))
    return transform(rotation("Z", 90), grip)


def trunk_point(pose, point):
    return pose.point("spine", Vector(point))


def mix(a, b, t):
    return Vector(a).lerp(Vector(b), t)


def curve(keys, t):
    """Monotone cubic through `(time, value)` keys.

    It never overshoots a key and comes to rest at every plateau and turning
    point, so a planted or lowered limb can't drift past where it should stop.
    """
    if t <= keys[0][0]:
        return keys[0][1]
    if t >= keys[-1][0]:
        return keys[-1][1]
    slopes = [(b[1] - a[1]) / (b[0] - a[0]) for a, b in zip(keys, keys[1:])]
    tangents = [0] + [0 if a * b <= 0 else 2 * a * b / (a + b) for a, b in zip(slopes, slopes[1:])] + [0]
    i = max(k for k, (time, _) in enumerate(keys) if time <= t)
    return hermite(keys[i], keys[i + 1], tangents[i], tangents[i + 1], t)


def hermite(start, end, speed_in, speed_out, t):
    """Cubic between two `(time, value)` keys with the given speeds at each."""
    h = end[0] - start[0]
    u = (t - start[0]) / h
    return ((2 * u ** 3 - 3 * u * u + 1) * start[1] + (u ** 3 - 2 * u * u + u) * h * speed_in
            + (3 * u * u - 2 * u ** 3) * end[1] + (u ** 3 - u * u) * h * speed_out)


class Foot:
    """A shoe that rolls about the front of its sole, the way a raised heel does."""

    def __init__(self, rig, side, x, toe_out):
        rest = Pose(rig)
        self.side, self.x = side, x
        self.turn = rotation("Z", side * toe_out)
        self.direction = foot_direction(side, toe_out)
        self.lateral = Vector((0, 0, 1)).cross(self.direction)
        self.sole = toe(side) - rest.rest(f"foot{side}")
        self.toe = (self.turn @ self.sole).y  # front of the sole ahead of the ankle

    def place(self, y, floor=0.0, pitch=0.0):
        """Ankle and shoe rotation for a foot planted with its flat ankle at `y`.

        `pitch` lifts the heel while the front of the sole stays exactly put.
        """
        turn = about(self.lateral, pitch) @ self.turn
        front = Vector((self.side * self.x, y, floor + SOLE)) + self.turn @ self.sole
        return front - turn @ self.sole, turn

    def heel(self, hip, y, floor, least):
        """The smallest heel lift, at least `least`, that keeps the leg from overreaching."""
        def spare(pitch):
            return LEG - (self.place(y, floor, pitch)[0] - hip).length

        if spare(least) >= 0:
            return least
        return solve(spare, least, 75)
