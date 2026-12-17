"""Conventional deadlift from the floor. Extend the knees, then bring the hips through."""

import math

from mathutils import Vector

from pose import IDENTITY, Pose, ease, lerp, rep, rotation, solve, transform

NAME = "deadlift"
FRAMES = 80
ACTIVE = {"hamstrings", "glutes", "lower back"}

PLATE = 0.205  # radius of the existing barbell plates
GRIP = 0.264


def animate(rig):
    rest = Pose(rig)
    hip, knee, ankle = [rest.rest(bone) for bone in ("thigh1", "shin1", "foot1")]
    hand = rest.hand_rotation(1, (0, 0, -1), (0, 1, 0))
    wrist = hand @ (rest.grip(1) - rest.rest("hand1"))
    reach = (rest.length("arm1", "forearm1") + rest.length("forearm1", "hand1")) * 0.996

    def pull(lift, hinge):
        pose = Pose(rig)
        # Knees clear the bar early. Reverse the sequence on the way down.
        clear = max(1 - lift / 0.47, 0)
        drive = ease((lift - 0.46) / 0.19)
        finish = max(2 * lift - 1, 0)
        shin = rotation("X", -2 + 12 * clear ** 2.5 + 3.4 * drive - 1.4 * finish ** 2)
        thigh = rotation("X", -66 * (1 - lift))
        pivot = ankle + shin @ (knee - ankle) + thigh @ (hip - knee)
        pose.turn(rotation("X", hinge))
        pose.hips((0, pivot.y, pivot.z))
        for side in (-1, 1):
            pose.delta[f"thigh{side}"] = thigh
            pose.delta[f"shin{side}"] = shin
            pose.delta[f"foot{side}"] = IDENTITY
        shoulder = pose.head("arm1")
        # Skim the shin, draw the shaft in as it clears the kneecaps,
        # then carry it forward with the thighs to lockout.
        shin_line = -0.088 - 0.006 * ease(lift / 0.17) + 0.008 * ease((lift - 0.2) / 0.14)
        y = shin_line + 0.022 * drive - 0.069 * finish ** 2
        dz = math.sqrt(reach ** 2 - (GRIP - wrist.x - shoulder.x) ** 2 - (y - wrist.y - shoulder.y) ** 2)
        return pose, Vector((0, y, shoulder.z - dz + wrist.z))

    start = solve(lambda a: pull(0, a)[1].z - PLATE, 52, 80)
    for frame in range(1, FRAMES + 2):
        lift = rep((frame - 1) / FRAMES, start=0.065, bottom=0.44, rise=0.535, end=0.94)
        pose, bar = pull(lift, lerp(start, 0, lift ** 1.65))
        for side in (-1, 1):
            grip = bar + Vector((side * GRIP, 0, 0))
            pose.hold(side, grip, (0, 0, -1), (0, 1, 0), (side * 0.45, 1, 0))
        pose.key(frame)
        if frame == 1:
            held = pose.placement("hand1", transform(IDENTITY, bar))
    return [("barbell", "hand1", held)]
