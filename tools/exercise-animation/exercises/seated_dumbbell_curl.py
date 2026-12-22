from grips import curl

NAME = "seated dumbbell curl"
FRAMES = 72
ACTIVE = {"biceps"}


def animate(rig):
    return curl(rig, FRAMES, "dumbbell", 11, seated=True)
