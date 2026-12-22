from grips import curl

NAME = "dumbbell reverse curl"
FRAMES = 72
ACTIVE = {"biceps", "forearms"}


def animate(rig):
    return curl(rig, FRAMES, "dumbbell", 8, reverse=True)
