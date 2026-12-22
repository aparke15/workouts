from grips import shrug

NAME = "dumbbell shrug"
FRAMES = 72
ACTIVE = {"traps"}


def animate(rig):
    return shrug(rig, FRAMES, "dumbbell", 0.296)
