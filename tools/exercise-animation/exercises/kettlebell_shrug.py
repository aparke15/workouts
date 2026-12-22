from grips import shrug

NAME = "kettlebell shrug"
FRAMES = 72
ACTIVE = {"traps"}


def animate(rig):
    return shrug(rig, FRAMES, "kettlebell", 0.326)
