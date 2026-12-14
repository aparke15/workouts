"""Bilateral squat, a dumbbell held upright against the chest."""

from mathutils import Vector

from pose import Pose, rep, rotation, transform

NAME = "goblet squat"
VARIANT = "dumbbell"
FRAMES = 72
ACTIVE = {"quads", "glutes"}

STANCE = 0.215  # ankle half-width, a little wider than the hips
TOE_OUT = 14  # degrees, on top of the shoe's own turn
# The bell's shaft centre and the two fists cupping its upper plate, in the
# rest-pose trunk frame.
BELL = Vector((0, -0.208, 1.255))
FIST = 0.062


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES)
        pose = Pose(rig)
        pose.turn(rotation("X", 30 * depth))
        pose.bend("spine", rotation("X", -10 * depth))
        pose.hips((0, 0.17 * depth, 0.905 - 0.4 * depth))
        for side in (-1, 1):
            pose.leg(side, (side * STANCE, 0.01, 0.09), (side * 0.55, -1, 0),
                     rotation("Z", side * TOE_OUT))
        trunk = pose.delta["spine"]
        bell = transform(trunk @ rotation("Y", -90), pose.point("spine", BELL))
        for side in (-1, 1):
            grip = pose.point("spine", BELL + Vector((side * FIST, 0, 0.04)))
            pose.hold(side, grip, trunk @ Vector((0, 0, 1)), trunk @ Vector((-side, 0, 0)),
                      trunk @ Vector((side * 0.12, -0.35, -1)))
        pose.key(frame)
        if attachments is None:
            attachments = [("dumbbell", "hand1", pose.placement("hand1", bell))]
    return attachments
