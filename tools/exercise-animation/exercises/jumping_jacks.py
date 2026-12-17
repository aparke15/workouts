"""Two soft landings per cycle, with full overhead arm sweeps."""

import math

from pose import ease, rotation
from .conditioning import SIDES, cycle, step

NAME = "jumping jacks"
FRAMES = 22
ACTIVE = set()


def movement(pose, t):
    beat = (2 * t) % 1
    flight = max(0, 1 - ((beat - 0.5) / 0.25) ** 2)
    opening = ease((min(t, 1 - t) * 2 - 0.25) * 2)
    arms = ease(min(t, 1 - t) * 2)
    spring = math.sin(math.pi * beat) ** 2
    # With feet wider than the hips, the same knee bend puts the pelvis lower.
    pose.hips((0, 0.025 * (1 - spring), 0.879 + 0.126 * spring - 0.044 * opening))
    for side in SIDES:
        step(pose, side, 0.069 + 0.305 * opening, 0, 0.077 * flight,
             3 + 12 * spring, 3 + 13 * opening)
        # Sweep slightly in front of the body. Bend the elbows to bring the
        # hands together above the crown, keeping the shoulders below 180°.
        plane = rotation("Z", -side * 14 * math.sin(math.pi * arms))
        pose.delta[f"arm{side}"] = plane @ rotation("Y", -side * 157 * arms)
        elbow = plane @ rotation("Y", -side * (157 * arms + 60 * arms ** 2)) @ rotation("X", -9)
        pose.delta[f"forearm{side}"] = elbow @ rotation("Z", side * (arms - 0.5) * 80)
        pose.delta[f"hand{side}"] = elbow @ rotation("Z", side * (arms - 0.5) * 168)
    return []


def animate(rig):
    return cycle(rig, FRAMES, movement)
