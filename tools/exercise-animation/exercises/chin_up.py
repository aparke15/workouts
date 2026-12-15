"""Shoulder-width supinated pull with elbows drawing in toward the ribs."""

from pose import rep
from pulls import pull, station

NAME = "chin-up"
VARIANT = "an underhand grip"
FRAMES = 76
ACTIVE = {"lats", "biceps"}


def animate(rig):
    for i in range(FRAMES + 1):
        lift = rep(i / FRAMES, start=0.05, bottom=0.42, rise=0.51, end=0.95)
        pull(rig, i + 1, lift, underhand=True)
    return station()
