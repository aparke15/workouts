from cables import lateral_raise

NAME = "bodyweight lateral raise"
FRAMES = 72
ACTIVE = {"side delts"}


def animate(rig):
    return lateral_raise(rig, FRAMES, bodyweight=True)
