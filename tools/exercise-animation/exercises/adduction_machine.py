from leg_machines import FRAMES, hip_machine

NAME = "adduction machine"
ACTIVE = {"adductors"}


def animate(rig):
    return hip_machine(rig, outward=False)
