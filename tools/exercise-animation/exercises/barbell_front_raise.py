from grips import front_raise

NAME = "barbell front raise"
FRAMES = 72
ACTIVE = {"front delts"}


def animate(rig):
    return front_raise(rig, FRAMES, "barbell")
