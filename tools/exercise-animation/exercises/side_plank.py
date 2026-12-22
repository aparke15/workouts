"""Forearm side plank: propped on the elbow, lift the hips into one line, then hold it."""

import math

from mathutils import Vector

from core_pose import lowest
from pose import Pose, align, ease, lerp, rotation, solve

NAME = "side plank"
VARIANT = "feet stacked"
FRAMES = 72
LOOP = False  # one lift that settles into the hold
SETUP = 34
ACTIVE = {"obliques"}

LOW, TOP = -1, 1  # right side down, chest toward +X, head toward -Y
ELBOW = 0.066  # the plank's elbow and wrist heights with the forearm on its edge
WRIST = 0.052
SOLE = [(0.054, 0), (0.059, 0.012), (0.059, 0.047)]  # shoe half-widths by height above the sole
STACK = 0.118  # ankle spacing with one shoe resting on the other
PARALLEL = 9.17  # degrees of toe-out built into the shoes


def lying(angle):
    """A body on its side, its line rising `angle` degrees from the feet to the head."""
    a = math.radians(angle)
    return align((0, 0, 1), (0, -1, 0), (0, -math.cos(a), math.sin(a)), (1, 0, 0))


def support(rig):
    rest = Pose(rig)
    upper = rest.length("arm1", "forearm1") * 0.999
    lower = rest.length("forearm1", "hand1")
    leg = (rest.length("thigh1", "shin1") + rest.length("shin1", "foot1")) * 0.996
    elbow = Vector((0, 0, ELBOW))
    wrist = elbow + Vector((math.sqrt(lower ** 2 - (WRIST - ELBOW) ** 2), 0, WRIST - ELBOW))
    hips = (rest.rest("thigh1") + rest.rest("thigh-1")) / 2

    def ankles(angle):
        """Ankle midpoint of the straight body hung from the shoulder over the elbow."""
        shoulder = elbow + Vector((0, 0, upper))
        return shoulder + lying(angle) @ (hips - rest.rest(f"arm{LOW}") - Vector((0, 0, leg)))

    def rise(angle):
        """Ankle midpoint height with the bottom shoe's outer edge on the floor."""
        turn = lying(angle)
        return -min((turn @ Vector((LOW * (STACK / 2 + width), 0, height - 0.09))).z for width, height in SOLE)

    straight = solve(lambda a: ankles(a).z - rise(a), 5, 40)
    feet = ankles(straight)

    def placed(angle):
        """Legs and pelvis in one line from the planted feet, the ribs bent over them at the waist."""
        pose = Pose(rig)
        body = lying(angle)
        pose.turn(body)
        middle = Vector((0, feet.y, rise(angle)))  # the stacked shoes roll on that edge
        pose.hips(middle + body @ Vector((0, 0, leg)))
        base = pose.head("spine")
        arm = rest.rest(f"arm{LOW}") - rest.rest("spine")

        def prop(ribs):
            return (base + lying(ribs) @ arm - elbow).length - upper

        ribs = solve(prop, angle - 1, angle + 60)
        pose.bend("spine", lying(ribs) @ body.transposed())
        pose.bend("head", lying(lerp(ribs, straight, 0.5)) @ lying(ribs).transposed())
        for side in (-1, 1):
            pose.leg(side, middle + body @ Vector((side * STACK / 2, 0, 0)), (1, 0, 0),
                     body @ rotation("Z", -side * PARALLEL))
        return pose

    down = solve(lambda a: lowest(placed(a), ("pelvis", f"thigh{LOW}")) + 0.002, straight - 18, straight - 0.5)
    return placed, down, straight, elbow, wrist


def animate(rig):
    placed, down, straight, elbow, wrist = support(rig)
    for frame in range(1, FRAMES + 2):
        pose = placed(lerp(down, straight, ease((frame - 3) / SETUP)))
        # Forearm flat and pointing ahead of the chest, thumb up, elbow under the shoulder.
        pose.hold(LOW, None, (1, 0, 0), (0, 1, 0), elbow - (pose.head(f"arm{LOW}") + wrist) / 2, wrist=wrist)
        # The top arm rests along the body, fist against the thigh.
        turn = pose.delta["pelvis"]
        pose.hold(TOP, pose.point("pelvis", (TOP * 0.22, -0.03, 0.812)), turn @ Vector((-0.05, -0.05, -1)),
                  turn @ Vector((-TOP, 0, 0)), turn @ Vector((TOP * 0.4, 1, 0)))
        pose.key(frame)
    return []
