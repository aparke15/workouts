"""One neutral-grip curl on the near side with the free arm at rest."""

from mathutils import Matrix

from grips import arm_arc
from pose import Pose, rep, rotation

NAME = "single-arm hammer curl"
FRAMES = 72
ACTIVE = {"biceps", "forearms"}
WORKING_SIDE = 1


def animate(rig):
    pose = Pose(rig)
    rest = rotation("X", -6) @ rotation("Y", 4)
    arm_arc(pose, -1, rotation("Y", 6), rest, rest @ rotation("Z", 90), 90)
    upper = rotation("Y", -8)
    for i in range(FRAMES + 1):
        lift = rep(i / FRAMES, start=0.05, bottom=0.41, rise=0.52, end=0.95)
        lower = rotation("X", -8 - 114 * lift) @ rotation("Y", -4)
        arm_arc(pose, 1, upper, lower, lower @ rotation("Z", -90), 90)
        pose.key(i + 1)
    return [("dumbbell", "hand1", Matrix.Translation(pose.grip(1)))]
