"""Floor bridge, arms beside the body, shoulders and feet planted."""

import math
from functools import lru_cache

import numpy as np
from mathutils import Vector

from pose import Pose, lerp, rep, rotation, solve
from skin import Skin

NAME = "glute bridge"
VARIANT = "bodyweight"
FRAMES = 72
ACTIVE = {"glutes"}


@lru_cache(maxsize=1)
def bridge_solver(rig):
    rest = Pose(rig)
    skin = Skin(rig)
    # The skull pivots at the neck. The nape blends into the upper back.
    skull = skin.rest[skin.rest[:, 2] > 1.65] - np.array(rest.rest("head"))
    support = (skin.rest[:, 2] > 1.27) & (skin.rest[:, 2] < 1.65)
    upper = rest.length("arm1", "forearm1")
    lower = rest.length("forearm1", "hand1")

    def rest_arms(pose):
        for side in (-1, 1):
            shoulder = pose.head(f"arm{side}")
            dz = 0.065 - shoulder.z
            elbow = shoulder + Vector((side * 0.09, -math.sqrt(upper ** 2 - 0.09 ** 2 - dz ** 2), dz))
            wrist = elbow + Vector((side * 0.01, -math.sqrt(lower ** 2 - 0.01 ** 2 - 0.016 ** 2), -0.016))
            pose.hold(side, None, (0, -1, 0), (0, 0, -1), elbow - shoulder, wrist=wrist)

    def supported(lift):
        pose = Pose(rig)
        # Roll from a supported pelvis onto the shoulder blades without lifting the head.
        for side in (-1, 1):
            pose.bend(f"scapula{side}", rotation("Z", side * (3 + 5 * lift)))
        pose.turn(rotation("X", lerp(-90, -115, lift)))
        pose.place("spine", (0, 0, rest.rest("arm1").z), (0, 0.073, 0.14))
        # Refit the head after settling the shoulder blades, since moving the
        # torso changes the neck pivot and thus the contact point on the skull.
        for _ in range(2):
            rest_arms(pose)
            pose.root.z += max(-float(skin.posed(pose)[support, 2].min()) - 0.001,
                               0.138 - pose.head("thigh1").z)
            neck = pose.head("head").z
            tilt = solve(lambda a: neck + np.min(skull @ np.array(rotation("X", a)[2])), -120, -60, steps=18)
            pose.delta["head"] = rotation("X", tilt)
        rest_arms(pose)
        return pose

    return supported


def animate(rig):
    supported = bridge_solver(rig)
    for frame in range(1, FRAMES + 2):
        lift = rep((frame - 1) / FRAMES, start=0.055, bottom=0.4, rise=0.555, end=0.955)
        pose = supported(lift)
        for side in (-1, 1):
            pose.leg(side, (side * 0.134, -0.827, 0.09), (side * 0.1, -0.45, 1))
        pose.key(frame)
    return []
