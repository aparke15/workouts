"""Fixed soft elbows, hands just forward of the body and level at the top."""

from cables import raise_dumbbells, standing
from pose import lerp, rep

NAME = "lateral raise"
VARIANT = "dumbbells"
ACTIVE = {"side delts"}
FRAMES = 72


def animate(rig):
    for frame in range(1, FRAMES + 2):
        lift = rep((frame - 1) / FRAMES, bottom=0.44, rise=0.52)
        pose = standing(rig)
        weights = raise_dumbbells(pose, lerp(6, 90, lift), 17)
        pose.key(frame)
    return weights
