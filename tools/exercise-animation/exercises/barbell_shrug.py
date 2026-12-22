from grips import shrug

NAME = "barbell shrug"
FRAMES = 72
ACTIVE = {"traps"}


def animate(rig):
    return shrug(rig, FRAMES, "barbell", 0.268, depth=-0.132)
