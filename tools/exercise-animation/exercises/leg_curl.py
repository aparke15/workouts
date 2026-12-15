from leg_machines import FRAMES, knee_machine

NAME = "leg curl"
VARIANT = "seated machine"
ACTIVE = {"hamstrings"}


def animate(rig):
    return knee_machine(rig, curl=True)
