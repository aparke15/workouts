"""Overhand pull-up, elbows down and slightly forward, quiet legs."""

from pose import rep
from pulls import pull, station

NAME = "pull-up"
VARIANT = "an overhand grip"
FRAMES = 80
ACTIVE = {"lats"}


def animate(rig):
    for i in range(FRAMES + 1):
        lift = rep(i / FRAMES, start=0.04, bottom=0.47, rise=0.52, end=0.96)
        down = rep(i / FRAMES, start=0, bottom=0.23, rise=0.72, end=0.98)
        pull(rig, i + 1, lift, down)
    return station()
