from grips import front_raise

NAME = "dumbbell front raise"
FRAMES = 72
ACTIVE = {"front delts"}


def animate(rig):
    return front_raise(rig, FRAMES, "dumbbell")
