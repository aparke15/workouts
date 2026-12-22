from grips import curl

NAME = "close-grip barbell curl"
FRAMES = 72
ACTIVE = {"biceps"}


def animate(rig):
    return curl(rig, FRAMES, "barbell", -3, narrow=True)
