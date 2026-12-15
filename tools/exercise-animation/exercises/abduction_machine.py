from leg_machines import FRAMES, hip_machine

NAME = "abduction machine"
ACTIVE = {"abductors"}


def animate(rig):
    return hip_machine(rig, outward=True)
