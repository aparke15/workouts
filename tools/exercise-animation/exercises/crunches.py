"""Crunch: curl the ribs up off the floor while the pelvis and lumbar stay down."""

from mathutils import Vector

from core_pose import curl, settle
from pose import lerp, rep

NAME = "crunches"
VARIANT = "arms crossed"
FRAMES = 64
ACTIVE = {"abs"}

LIFT = 14  # enough to clear the shoulder blades; more would peel the lumbar off the floor
TILT = (10, 17)  # the pelvis stays tucked so the lumbar hollow presses down
NOD = (2, 13)
HIP_Y = 0.0
HEELS = 0.56  # ankles ahead of the hips, for roughly right-angled knees
FEET = 0.14
# Crossed arms in the rest-pose trunk frame, as grip, knuckles and elbow. The forearms
# cross over the breastbone, left over right, with a fist close over each side of the
# chest, touching lightly rather than sinking in.
ARMS = {-1: (Vector((0.104, -0.166, 1.439)), Vector((1, 0.133, 0.729)), Vector((-1.878, -0.857, -0.859))),
        1: (Vector((-0.116, -0.259, 1.439)), Vector((-1, 0.433, 1)), Vector((1.524, -0.473, -0.777)))}


def animate(rig):
    for frame in range(1, FRAMES + 2):
        up = rep((frame - 1) / FRAMES, start=0.04, bottom=0.4, rise=0.5, end=0.95)
        pose = curl(rig, lerp(*TILT, up), LIFT * up, lerp(*NOD, up))
        pose.hips((0, HIP_Y, 0.14))
        settle(pose)
        for side in (-1, 1):
            pose.leg(side, (side * FEET, HIP_Y - HEELS, 0.09), (side * 0.06, 0, 1))
            trunk = pose.delta["spine"]
            grip, knuckles, elbow = ARMS[side]
            pose.hold(side, pose.point("spine", grip), trunk @ knuckles, trunk @ Vector((0, 1, 0)), trunk @ elbow)
        pose.key(frame)
    return []
