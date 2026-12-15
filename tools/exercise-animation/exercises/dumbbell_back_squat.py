"""Dumbbell squat with the weights hanging at the sides."""

from pose import lerp, rep
from squats_pose import SIDES, STANDING, hang, squat

NAME = "dumbbell back squat"
VARIANT = "dumbbells at sides"
FRAMES = 72
ACTIVE = {"quads", "glutes"}

LOAD = 16  # kg in each hand
BOTTOM = 0.475


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.05, bottom=0.45, rise=0.53, end=0.93)
        held = {}

        def arms(pose):
            for side in SIDES:
                # Straight arms open slightly so the weights pass outside the legs.
                held[side] = hang(pose, side, out=lerp(0.085, 0.16, depth))

        pose = squat(rig, lerp(STANDING, BOTTOM, depth), lerp(3, 34, depth), arms, stance=0.2,
                     loads=lambda pose: [(LOAD, held[side].translation) for side in SIDES])
        pose.key(frame)
        if attachments is None:
            attachments = [("dumbbell", f"hand{side}", pose.placement(f"hand{side}", held[side])) for side in SIDES]
    return attachments
