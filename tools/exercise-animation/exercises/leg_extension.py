from leg_machines import FRAMES, knee_machine

NAME = "leg extension"
ACTIVE = {"quads"}


def animate(rig):
    return knee_machine(rig, curl=False)
