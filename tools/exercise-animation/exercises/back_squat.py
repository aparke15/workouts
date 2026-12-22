"""High-bar back squat: bar across the upper traps, grip just outside the shoulders."""

from mathutils import Vector

from pose import lerp, rep, transform
from squats_pose import SIDES, STANDING, squat, trunk_point

NAME = "back squat"
FRAMES = 72
ACTIVE = {"quads", "glutes"}

BAR = Vector((0, 0.1176, 1.5))  # rest-pose trunk frame, resting on the traps
GRIP = 0.4
LOAD = 60  # kg
# Knees unlocked. From a locked stance the hips jump 3 cm forward as soon as
# they can balance the bar.
TOP = STANDING - 0.005
BOTTOM = 0.465  # hip joints level with the knees


def arms(pose):
    trunk = pose.delta["spine"]
    for side in SIDES:
        pose.hold(side, trunk_point(pose, BAR + Vector((side * GRIP, 0, 0))),
                  trunk @ Vector((0, 0.15, 1)), trunk @ Vector((0, -1, 0.15)),
                  trunk @ Vector((side * 0.35, 0.7, -1)))


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.05, bottom=0.46, rise=0.53, end=0.93)
        pose = squat(rig, lerp(TOP, BOTTOM, depth), lerp(4, 42, depth), arms, stance=0.215,
                     loads=lambda pose: [(LOAD, trunk_point(pose, BAR))])
        pose.key(frame)
        if attachments is None:
            # The trunk carries the bar. The hands only follow it.
            bar = transform(pose.delta["spine"], trunk_point(pose, BAR))
            attachments = [("barbell", "spine", pose.placement("spine", bar))]
    return attachments
