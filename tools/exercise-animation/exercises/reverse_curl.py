from grips import curl

NAME = "reverse curl"
VARIANT = "barbell"
FRAMES = 72
ACTIVE = {"biceps", "forearms"}


def animate(rig):
    return curl(rig, FRAMES, "barbell", 4, reverse=True)
