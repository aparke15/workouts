from grips import curl

NAME = "barbell curl"
FRAMES = 72
ACTIVE = {"biceps"}


def animate(rig):
    return curl(rig, FRAMES, "barbell", 0)
