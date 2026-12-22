"""World-space posing for the shared rig.

A pose stores one world rotation per bone, as a delta from the rest pose in
armature space, plus the pelvis head position. Limbs are solved with two-bone
IK and keyed as ordinary local rotations, so the exporter reads them exactly
like the hand-keyed curl and deadlift. Every movement uses the same solver and
the same forearm twist split. Fix deformation problems here or in the rig,
never in a single exercise.
"""

import math

from mathutils import Matrix, Vector

IDENTITY = Matrix.Identity(3)
# Rest hands hang with the palm facing forward and the fingers wrapped
# around a lateral grip axis.
REST_PALM = Vector((0, -1, 0))
# Pronation lives along the forearm as well as at the wrist. Half the hand's
# twist about the forearm axis moves into the forearm bone.
FOREARM_TWIST = 0.5
REACH_LIMIT = 0.997
# For a straight-arm movement, keep just enough bend to define the elbow plane.
STRAIGHT = 0.99998


def rotation(axis, degrees):
    return Matrix.Rotation(math.radians(degrees), 3, axis)


def about(axis, degrees):
    return Matrix.Rotation(math.radians(degrees), 3, Vector(axis).normalized())


def basis(primary, secondary):
    a = Vector(primary).normalized()
    b = Vector(secondary)
    b = (b - a * b.dot(a)).normalized()
    return Matrix((a, b, a.cross(b))).transposed()


def align(rest_primary, rest_secondary, primary, secondary):
    """Rotation taking one orthonormalised frame onto another."""
    return basis(primary, secondary) @ basis(rest_primary, rest_secondary).transposed()


def ease(t):
    t = min(1, max(0, t))
    return 0.5 - 0.5 * math.cos(math.pi * t)


def lerp(a, b, t):
    return a + (b - a) * t


def rep(phase, start=0.05, bottom=0.47, rise=0.55, end=0.95):
    """0 at the top, eased to 1 at the bottom, with pauses at both ends."""
    if phase < (bottom + rise) / 2:
        return ease((phase - start) / (bottom - start))
    return 1 - ease((phase - rise) / (end - rise))


def periodic(keys, phase):
    """Smooth Hermite curve through (phase, value) keys that wraps at 1."""
    keys = sorted(keys)
    n = len(keys)
    times = [t for t, _ in keys]
    values = [v for _, v in keys]

    def time(k):
        return times[k % n] + (k // n)

    def slope(k):
        return (values[(k + 1) % n] - values[(k - 1) % n]) / (time(k + 1) - time(k - 1))

    phase %= 1
    i = max((k for k in range(n) if times[k] <= phase), default=-1)
    start, end = time(i), time(i + 1)
    h = end - start
    t = (phase - start) / h
    a, b = values[i % n], values[(i + 1) % n]
    return ((2 * t ** 3 - 3 * t * t + 1) * a + (t ** 3 - 2 * t * t + t) * h * slope(i)
            + (-2 * t ** 3 + 3 * t * t) * b + (t ** 3 - t * t) * h * slope(i + 1))


def twist_angle(matrix, axis):
    """Signed twist of a rotation about an axis (swing-twist decomposition)."""
    q = matrix.to_quaternion()
    projection = Vector((q.x, q.y, q.z)).dot(axis)
    return 2 * math.atan2(projection, q.w)


class Bone:
    """Plain copy of a rest bone. Blender may reallocate its own wrappers while keying."""

    def __init__(self, bone):
        self.name = bone.name
        self.head_local = bone.head_local.copy()
        self.tail_local = bone.tail_local.copy()
        self.matrix = bone.matrix_local.to_3x3()
        self.parent = bone.parent.name if bone.parent else None
        self.children = [child.name for child in bone.children]


class Pose:
    def __init__(self, rig):
        self.rig = rig
        self.bones = {bone.name: Bone(bone) for bone in rig.data.bones}
        self.root = self.bones["pelvis"].head_local.copy()
        self.delta = {name: IDENTITY.copy() for name in self.bones}

    def rest(self, name):
        return self.bones[name].head_local.copy()

    def head(self, name):
        bone = self.bones[name]
        if bone.parent is None:
            return self.root.copy()
        return self.point(bone.parent, bone.head_local)

    def point(self, name, rest_point):
        """World position of a rest-pose point carried rigidly by a bone."""
        bone = self.bones[name]
        return self.head(name) + self.delta[name] @ (Vector(rest_point) - bone.head_local)

    def turn(self, matrix, pivot=None):
        """Rotate the whole figure, about a world pivot or the pelvis head."""
        if pivot is not None:
            self.root = pivot + matrix @ (self.root - pivot)
        for name in self.delta:
            self.delta[name] = matrix @ self.delta[name]

    def bend(self, name, matrix):
        """Rotate a bone and everything below it about its head."""
        stack = [self.bones[name]]
        while stack:
            bone = stack.pop()
            self.delta[bone.name] = matrix @ self.delta[bone.name]
            stack.extend(self.bones[child] for child in bone.children)

    def place(self, name, rest_point, target):
        """Translate the figure so a carried rest point lands on a target."""
        self.root += Vector(target) - self.point(name, rest_point)

    def hips(self, target):
        """Translate the figure so the midpoint of the hip joints lands on a target."""
        middle = (self.rest("thigh1") + self.rest("thigh-1")) / 2
        self.place("pelvis", middle, target)

    def elevate(self, degrees):
        """Set both shoulder blades relative to the rib cage before solving the arms."""
        for side in (-1, 1):
            self.delta[f"scapula{side}"] = self.delta["spine"] @ rotation("Y", -side * degrees)

    def length(self, a, b):
        return (self.rest(b) - self.rest(a)).length

    def reach(self, upper, lower, end, target, pole, rest_pole, limit=REACH_LIMIT):
        """Two-bone IK putting `end`'s head on `target` with the middle joint toward `pole`.

        A target up to 3 mm past the soft limit is pulled in, so nearly straight
        limbs keep a definite bend direction. Anything further is an authoring error.
        """
        start = self.head(upper)
        first, second = self.length(upper, lower), self.length(lower, end)
        offset = Vector(target) - start
        distance = offset.length
        assert distance <= (first + second) * limit + 0.003, (upper, distance, first + second)
        assert distance >= abs(first - second), (upper, distance)
        axis = offset / distance
        distance = min(distance, (first + second) * limit)
        target = start + axis * distance
        side = Vector(pole) - axis * Vector(pole).dot(axis)
        side.normalize()
        along = (first * first - second * second + distance * distance) / (2 * distance)
        middle = start + axis * along + side * math.sqrt(max(0, first * first - along * along))
        hinge = axis.cross(side)
        rest_axis = (self.rest(end) - self.rest(upper)).normalized()
        rest_side = Vector(rest_pole) - rest_axis * Vector(rest_pole).dot(rest_axis)
        rest_hinge = rest_axis.cross(rest_side.normalized())
        self.delta[upper] = align(self.rest(lower) - self.rest(upper), rest_hinge,
                                  middle - start, hinge)
        self.delta[lower] = align(self.rest(end) - self.rest(lower), rest_hinge,
                                  Vector(target) - middle, hinge)
        return middle

    def leg(self, side, ankle, knee, foot=IDENTITY):
        """Place an ankle with the knee pointing along `knee`.

        `foot` is the shoe's world rotation, or None to keep the rest ankle angle.
        """
        self.reach(f"thigh{side}", f"shin{side}", f"foot{side}", ankle, knee, (0, -1, 0))
        self.delta[f"foot{side}"] = (self.delta[f"shin{side}"] if foot is None else foot).copy()

    def grip(self, side):
        """Rest-pose grip centre of a hand, shared with the props."""
        return self.rest(f"hand{side}") + Vector((side * 0.006, -0.003, -0.085))

    def hand_rotation(self, side, direction, palm):
        bone = self.bones[f"hand{side}"]
        return align(bone.tail_local - bone.head_local, REST_PALM, direction, palm)

    def hold(self, side, grip, direction, palm, elbow, wrist=None, limit=REACH_LIMIT,
             pronated=False, forearm_roll=None, unwind=(0, 0.18)):
        """Put a hand's grip centre (or its wrist) on a world point.

        `direction` runs from the wrist to the knuckles. `palm` points from the
        palm into the closed fingers, as the bar would sit. `unwind` is the
        upper-arm elevation where excess shoulder twist starts to ease out, and
        the range it takes. Widen it when a fast arm crosses that range between
        two samples, which would snap the muscle outlines around the arm.
        """
        hand = self.hand_rotation(side, direction, palm)
        if wrist is None:
            wrist = Vector(grip) - hand @ (self.grip(side) - self.rest(f"hand{side}"))
        self.reach(f"arm{side}", f"forearm{side}", f"hand{side}", wrist, elbow, (0, 1, 0), limit)
        forearm = f"forearm{side}"
        axis = (self.rest(f"hand{side}") - self.rest(forearm)).normalized()
        relative = self.delta[forearm].transposed() @ hand
        angle = twist_angle(relative, axis)
        if pronated:
            # A fully overhand grip straddles the signed +/- pi boundary.
            # Keep the thumb turning inward even as the elbow flexes.
            angle = side * ((side * angle) % math.tau)
        # A deep turnover can bring the hand and forearm into opposition.
        # There is no unique twist there, so the lift may key the roll.
        roll = angle * FOREARM_TWIST if forearm_roll is None else math.radians(forearm_roll)
        self.delta[forearm] = self.delta[forearm] @ Matrix.Rotation(roll, 3, axis)
        # At overhead lockout the nearly straight elbow no longer fixes
        # the upper arm's roll. Let it follow the turning forearm so the
        # shoulder cap stays on the front of the joint. Rotating around
        # the shoulder-to-elbow axis keeps both ends and the grip fixed.
        upper = f"arm{side}"
        long_axis = (self.rest(forearm) - self.rest(upper)).normalized()
        arm = self.delta[upper] @ long_axis
        elevation = (self.delta["spine"].transposed() @ arm).z
        straight = arm.dot(self.delta[forearm] @ axis)
        follow = ease((elevation - 0.25) / 0.75) * ease((straight + 0.15) / 1.15)
        if follow and roll * side > 0:
            self.delta[upper] = self.delta[upper] @ Matrix.Rotation(follow * roll, 3, long_axis)
        # Below shoulder height an overhand grip can wind the upper arm
        # past a quarter turn, even with little movement of the elbow.
        # Ease that excess out of the shoulder without moving any joint.
        top, span = unwind
        if elevation < top:
            blade = self.delta[f"scapula{side}"]
            twist = twist_angle(blade.transposed() @ self.delta[upper], long_axis)
            excess = abs(twist) - math.radians(60)
            if excess > 0:
                limited = excess / math.sqrt(1 + (excess / math.radians(12)) ** 2)
                release = math.copysign(excess - limited, twist) * ease((top - elevation) / span)
                self.delta[upper] = self.delta[upper] @ Matrix.Rotation(-release, 3, long_axis)
        self.delta[f"hand{side}"] = hand

    def placement(self, joint, world):
        """Express a world prop placement in the rest pose of the joint carrying it."""
        delta = self.delta[joint]
        result = (delta.transposed() @ world.to_3x3()).to_4x4()
        result.translation = self.rest(joint) + delta.transposed() @ (world.translation - self.head(joint))
        return result

    def key(self, frame):
        # Look each pose bone up afresh: inserting keys can rebuild the pose channels.
        for name, bone in self.bones.items():
            parent = self.delta[bone.parent] if bone.parent else IDENTITY
            local = bone.matrix.transposed() @ parent.transposed() @ self.delta[name] @ bone.matrix
            pose_bone = self.rig.pose.bones[name]
            pose_bone.rotation_quaternion = local.to_quaternion()
            pose_bone.keyframe_insert("rotation_quaternion", frame=frame)
        pelvis = self.bones["pelvis"]
        pose_bone = self.rig.pose.bones["pelvis"]
        pose_bone.location = pelvis.matrix.transposed() @ (self.root - pelvis.head_local)
        pose_bone.keyframe_insert("location", frame=frame)


def transform(matrix, translation):
    result = matrix.to_4x4()
    result.translation = Vector(translation)
    return result


def toe(side):
    """Rest-pose front of a shoe's sole, where it meets the floor in prone work."""
    return Vector((side * 0.159, -0.196, 0.008))


def solve(function, low, high, steps=48):
    """Bisect a monotonic function for its root between two bounds."""
    sign = function(low) < 0
    assert sign != (function(high) < 0), "no root between the bounds"
    for _ in range(steps):
        middle = (low + high) / 2
        if (function(middle) < 0) == sign:
            low = middle
        else:
            high = middle
    return (low + high) / 2
