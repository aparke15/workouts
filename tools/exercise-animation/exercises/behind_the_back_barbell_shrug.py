from grips import shrug

NAME = "behind the back barbell shrug"
FRAMES = 72
ACTIVE = {"traps"}


def animate(rig):
    return shrug(rig, FRAMES, "barbell", 0.253, depth=0.145)
