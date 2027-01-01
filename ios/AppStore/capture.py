"""Capture the App Store screenshots in one command. See README.md here.

    python3 ios/AppStore/capture.py [--device medium|large|duo-outer|duo-inner] [--dirty] [--out FOLDER]
"""
import argparse
from datetime import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import uuid
from zoneinfo import ZoneInfo

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.dont_write_bytecode = True
sys.path[:0] = [str(HERE.parent / "VisualTests"), str(HERE.parent / "scripts")]
from prepare import export_tree  # noqa: E402
from turn import take_turn  # noqa: E402

ZONE = "America/New_York"
# A Wednesday, so the client is halfway through a training week.
NOW = int(datetime(2026, 12, 16, 9, 41, tzinfo=ZoneInfo(ZONE)).timestamp() * 1000)
# Each size: the simulator that has it, its pixels, and for a Duo the hinge's angle in degrees.
DEVICES = {
    "medium": ("iPhone 18 Pro", (1206, 2622), None),
    "large": ("iPhone 18 Pro Max", (1320, 2868), None),
    "duo-outer": ("iPhone Duo", (1398, 2034), 0),
    "duo-inner": ("iPhone Duo", (2007, 2853), 180),
}
ACCOUNTS = ("sam", "avery")
# The order they appear in on the App Store. The first three show in search results.
ORDER = ("logging", "clients", "guide", "program", "progress", "muscles", "history", "calendar", "timers", "weight")


def run(*command, log=None, **options):
    if log:
        with log.open("w") as out:
            done = subprocess.run(command, stdout=out, stderr=subprocess.STDOUT, **options)
        if done.returncode:
            tail = "\n".join(log.read_text(errors="replace").splitlines()[-40:])
            raise SystemExit(f"{tail}\n{command[0]} {command[1]} failed. The whole log is {log}")
        return ""
    return subprocess.run(command, check=True, text=True, stdout=subprocess.PIPE, **options).stdout


def simulator(name):
    """An existing simulator of this model that nobody is using, on the newest iOS."""
    runtimes = json.loads(run("xcrun", "simctl", "list", "devices", "available", "--json"))["devices"]
    version = lambda key: [int(n) for n in re.findall(r"\d+", key)]
    for runtime in sorted((r for r in runtimes if ".iOS-" in r), key=version, reverse=True):
        for device in runtimes[runtime]:
            if device["name"] == name and device["state"] == "Shutdown":
                return device["udid"]
    raise SystemExit(f"No shut-down {name} simulator. Add one in Xcode, or shut the running one down.")


def source(dirty):
    tree = export_tree("HEAD", "app-store")
    if dirty:
        shutil.rmtree(tree / "ios")
        shutil.copytree(ROOT / "ios", tree / "ios", ignore=shutil.ignore_patterns(".build", "__pycache__"))
    shutil.copyfile(HERE / "StoreScreenshots.swift", tree / "ios/WorkoutGuyUITests/StoreScreenshots.swift")
    return tree


def png_size(path):
    """Pixels of an opaque PNG. App Store Connect refuses an alpha channel."""
    head = path.read_bytes()[:26]
    if head[:8] != b"\x89PNG\r\n\x1a\n" or head[25] not in (0, 2):
        raise SystemExit(f"{path} is not a PNG without alpha")
    return struct.unpack(">II", head[16:24])


def collect(exported, folder, size):
    folder.mkdir(parents=True)
    names = set()
    for case in json.loads((exported / "manifest.json").read_text()):
        for item in case["attachments"]:
            found = re.match(r"store-([a-z]+)", item["suggestedHumanReadableName"])
            if not found:
                continue
            name = found[1]
            picture = exported / item["exportedFileName"]
            if png_size(picture) != size:
                raise SystemExit(f"{name} is {png_size(picture)}, not {size}")
            names.add(name)
            shutil.copyfile(picture, folder / f"{ORDER.index(name) + 1:02}-{name}.png")
    if names != set(ORDER):
        raise SystemExit(f"Missing screenshots: {', '.join(sorted(set(ORDER) - names))}")


def shoot(key, products, state, work, out):
    name, size, hinge = DEVICES[key]
    udid = simulator(name)
    app = products / "Debug-iphonesimulator/WorkoutGuy.app"
    bundle = plistlib.loads((app / "Info.plist").read_bytes())["CFBundleIdentifier"]
    print(f"{key}: {name}", flush=True)
    run("xcrun", "simctl", "boot", udid)
    try:
        run("xcrun", "simctl", "bootstatus", udid)
        run("xcrun", "simctl", "status_bar", udid, "override", "--time", "09:41", "--batteryState", "charged",
            "--batteryLevel", "100", "--wifiMode", "active", "--wifiBars", "3", "--cellularMode", "active",
            "--cellularBars", "4", "--dataNetwork", "wifi")
        run("xcrun", "simctl", "ui", udid, "appearance", "dark")
        run("xcrun", "simctl", "install", udid, str(app))
        home = Path(run("xcrun", "simctl", "get_app_container", udid, bundle, "data").strip())
        env = {**os.environ, "TEST_RUNNER_STORE_NOW": str(NOW), "TEST_RUNNER_STORE_SIZE": f"{size[0]}x{size[1]}"}
        if hinge is not None:
            env["TEST_RUNNER_STORE_HINGE"] = str(hinge)
        for account in ACCOUNTS:
            scope = str(uuid.uuid4()).upper()
            folder = home / "Library/Application Support/UITests" / scope / "synthetic-account"
            folder.mkdir(parents=True)
            shutil.copyfile(state, folder / "server.json")
            env[f"TEST_RUNNER_STORE_{account.upper()}"] = scope
        plan, = products.glob("*.xctestrun")
        result = work / f"{key}.xcresult"
        try:
            run("xcodebuild", "test-without-building", "-xctestrun", str(plan), "-destination", f"id={udid}",
                "-parallel-testing-enabled", "NO", "-only-testing:WorkoutGuyUITests/StoreScreenshots",
                "-resultBundlePath", str(result), log=work / f"{key}.log", env=env)
        finally:
            if result.exists():
                run("xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
                    "--output-path", str(work / key))
        collect(work / key, out / key, size)
    finally:
        for command in (("status_bar", udid, "clear"), ("uninstall", udid, bundle), ("shutdown", udid)):
            subprocess.run(["xcrun", "simctl", *command], check=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", choices=DEVICES, action="append", help="only this size, may be repeated")
    parser.add_argument("--dirty", action="store_true", help="use uncommitted changes under ios/")
    parser.add_argument("--out", type=Path, help="a new folder for the pictures")
    args = parser.parse_args()
    work = Path(tempfile.mkdtemp(prefix="app-store-"))
    out = (args.out or work / "screenshots").resolve()
    if out.exists():
        raise SystemExit(f"{out} exists already")
    state = work / "server.json"
    run("node", str(ROOT / "scripts/app-store/write-state.ts"), str(state), str(NOW), env={**os.environ, "TZ": ZONE})
    ticket = take_turn()  # Another run on this Mac would slow the animations and time these tests out.
    tree = source(args.dirty)
    built, failed = False, []
    try:
        print("Building", flush=True)
        run("xcodebuild", "build-for-testing", "-project", str(tree / "ios/WorkoutGuy.xcodeproj"), "-scheme", "WorkoutGuy",
            "-destination", "generic/platform=iOS Simulator", "-configuration", "Debug", "-derivedDataPath",
            str(work / "build"), "ONLY_ACTIVE_ARCH=YES", "ARCHS=arm64", "CODE_SIGNING_ALLOWED=NO", log=work / "build.log")
        built = True
        for key in args.device or DEVICES:
            try:
                shoot(key, work / "build/Build/Products", state, work, out)
            except (SystemExit, subprocess.CalledProcessError) as error:
                print(f"{key} failed: {error}", flush=True)
                failed.append(key)
    finally:
        shutil.rmtree(tree)
        if built:
            shutil.rmtree(work / "build")
        if ticket:
            ticket.unlink(missing_ok=True)
    print(f"Screenshots are in {out}")
    if failed:
        raise SystemExit(f"Incomplete: {', '.join(failed)}. Logs and partial pictures are in {work}")


if __name__ == "__main__":
    main()
