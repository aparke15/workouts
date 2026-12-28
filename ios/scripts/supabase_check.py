"""Serialize the isolated client test on Gaius, before any local services start."""
import argparse
import platform
import subprocess
from uuid import UUID

from turn import take_turn
from verify import output, template


def run(simulator, goals=False):
    runner = "goal-run" if goals else "run"
    command = ["node", f"scripts/ios-supabase/{runner}.ts"]
    if not simulator:
        return subprocess.call(command)

    # A selected simulator is a device type/runtime template only. Never
    # boot, install on, read the Keychain of or delete the selected device.
    _, device_type, runtime = template()
    if not device_type.startswith("com.apple.CoreSimulator.SimDeviceType.iPhone-") or not runtime.startswith(
            "com.apple.CoreSimulator.SimRuntime.iOS-"):
        raise SystemExit("Select an iPhone simulator with SIMULATOR_UDID")
    device = str(UUID(output("xcrun", "simctl", "create", "WorkoutGuy-Supabase", device_type, runtime))).upper()
    try:
        subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], check=True, timeout=180)
        return subprocess.call([*command, device])
    finally:
        subprocess.run(["xcrun", "simctl", "delete", device], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--simulator", action="store_true", help="Use a disposable iPhone instead of macOS")
    parser.add_argument("--goals", action="store_true", help="Rehearse versioned goal review on a fresh private stack")
    options = parser.parse_args()
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        parser.error("Run the native Supabase and Swift test on an Apple silicon Mac")
    take_turn()
    raise SystemExit(run(options.simulator, options.goals))
