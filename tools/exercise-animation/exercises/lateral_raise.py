"""Fixed soft elbows, hands just forward of the body and level at the top."""

from cables import lateral_raise

NAME = "lateral raise"
VARIANT = "dumbbells"
ACTIVE = {"side delts"}
FRAMES = 72


def animate(rig):
    return lateral_raise(rig, FRAMES)
