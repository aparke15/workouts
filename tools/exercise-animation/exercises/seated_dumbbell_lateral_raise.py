from cables import lateral_raise

NAME = "seated dumbbell lateral raise"
FRAMES = 72
ACTIVE = {"side delts"}


def animate(rig):
    return lateral_raise(rig, FRAMES, seated=True)
