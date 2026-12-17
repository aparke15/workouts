"""Floor bridge, arms beside the body, shoulders and feet planted."""

import math

from mathutils import Vector

from pose import Pose, lerp, rep, rotation, solve

NAME = "glute bridge"
VARIANT = "bodyweight"
FRAMES = 72
ACTIVE = {"glutes"}

# Posterior profile (depth, height) of the shared upper back and skull.
BACK = [(0.1305, 1.404), (0.129, 1.421), (0.107, 1.489), (0.072, 1.58)]
HEAD = [(0.094, 1.717), (0.095, 1.747), (0.092, 1.773)]


def clearance(profile, pivot, angle):
    """Pivot height that leaves the lowest point of the rotated profile on the mat."""
    turn = rotation("X", angle)
    return -min((turn @ Vector((0, y, z - pivot))).z for y, z in profile)


def animate(rig):
    rest = Pose(rig)
    upper = rest.length("arm1", "forearm1")
    lower = rest.length("forearm1", "hand1")
    for frame in range(1, FRAMES + 2):
        lift = rep((frame - 1) / FRAMES, start=0.055, bottom=0.4, rise=0.555, end=0.955)
        pose = Pose(rig)
        angle = lerp(-90, -115, lift)
        pose.turn(rotation("X", angle))
        # Roll from a supported pelvis onto the shoulder blades without lifting the head.
        shoulder = pose.rest("arm1")
        height = max(clearance(BACK, shoulder.z, angle),
                     0.138 - (pose.head("thigh1") - pose.head("arm1")).z)
        pose.place("spine", shoulder, (shoulder.x, 0.073, height))
        neck = pose.head("head").z
        tilt = solve(lambda a: neck - clearance(HEAD, pose.rest("head").z, a), -120, -60)
        pose.delta["head"] = rotation("X", tilt)
        for side in (-1, 1):
            pose.leg(side, (side * 0.134, -0.827, 0.09), (side * 0.1, -0.45, 1))
            # Rest elbows and closed hands along the floor.
            shoulder = pose.head(f"arm{side}")
            dz = 0.065 - shoulder.z
            elbow = shoulder + Vector((side * 0.09, -math.sqrt(upper ** 2 - 0.09 ** 2 - dz ** 2), dz))
            wrist = elbow + Vector((side * 0.01, -math.sqrt(lower ** 2 - 0.01 ** 2 - 0.016 ** 2), -0.016))
            pose.hold(side, None, (0, -1, 0), (0, 0, -1), elbow - shoulder, wrist=wrist)
        pose.key(frame)
    return []
