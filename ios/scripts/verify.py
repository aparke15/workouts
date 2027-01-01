"""One isolated XCTest pass, full or focused. See ios/README.md."""
import argparse
from collections import Counter
from contextlib import contextmanager
import json
import math
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

import slim
from turn import take_turn

# Exclude only reviewed pure cases that actually passed on this host.
# Keep resource bundles, Keychain and whole integration suites (some use SQLite indirectly).
PURE_METHODS = {"WorkoutKitTests/WorkoutStoreTests/" + name for name in (
    "testFractionalWeightEntryRoundTripsLocalizedSeparators", "testGymFloorEquipmentAndWarmupEligibility",
    "testIntervalClockCountdownPauseSkipAndNoMissedCues", "testIntervalDelayedWakeAndPausedSkipCue",
    "testIntervalFormatsBoundsAndResults", "testJSONEscapesAndExactEnvelopeTimestamps",
    "testProgramCopyNameMatchesWebWhitespaceAndCodeUnits", "testTimedSetClockDoesNotCompleteAtGoalAndFillsOnlyOnStop",
    "testTimedSetMissedCountdownCuesOnlyStartInFirstSecond",
)}
PURE_METHODS.add("WorkoutDomainTests/WorkoutHistoryTests/testDraftPreservesSecondsAndUsesLocalMinutesWhenMoved")
PURE_METHODS.update({
    "WorkoutDomainTests/RuleTests/testPerSideCatalogAndExplicitSettingsMatchWeb",
    "WorkoutDomainTests/RuleTests/testNumbersMissingNullAndNestedReferences",
    "WorkoutDomainTests/RuleTests/testFrozenWeekAndPropagatingOverride",
    "WorkoutDomainTests/RuleTests/testIntervalBoundariesAndFinalRest",
    "WorkoutDomainTests/RuleTests/testPlateTiesNearestLoadsAndWarmups",
    "WorkoutDomainTests/RestTests/testRestDecisionsForUnevenRoundsDropsSkipsAndEdits",
    "WorkoutDomainTests/RestTests/testReconcileOneAlertOnRelaunchPauseDenialReplacementAndExpiry",
    "WorkoutDomainTests/ReviewRegressionTests/testFractionalWorkoutEditsPreserveDurationAndFixtureInput",
    "WorkoutDomainTests/ReviewRegressionTests/testCheckInWithUnpairedSurrogateSurvivesBackup",
    "WorkoutDomainTests/ReviewRegressionTests/testNullGoalWeightIsComparedAsZeroOnlyWhenPresent",
    "WorkoutDomainTests/ReviewRegressionTests/testSeparateObjectAndArraySupersetIDsDoNotLink",
    "WorkoutDomainTests/ReviewRegressionTests/testJSONKeepsDistinctStringsAndKeysThroughReferencesAndRoundTrip",
    "WorkoutDomainTests/ReviewRegressionTests/testJSONRejectsTruncatedTokensAndTrailingData",
    "WorkoutDomainTests/ReviewRegressionTests/testOverlayBackupAndRestoreKeepBothIDsAndUnknownFields",
    "WorkoutDomainTests/ReviewRegressionTests/testProgramImportPreservesExactReferencesAndUnknownKeys",
    "WorkoutDomainTests/ReviewRegressionTests/testNullStartWeightParticipatesInArithmeticWhileMissingStaysAbsent",
    "WorkoutDomainTests/ReviewRegressionTests/testNullAndMissingSupersetIDsStaySeparateInBothOrders",
    "WorkoutDomainTests/ReviewRegressionTests/testFractionalTimesOrderWithinMillisecondAndKeepDistinctIDs",
    "WorkoutDomainTests/ReviewRegressionTests/testLoneSurrogatesStayDistinctThroughBackupAndFailLossyStringConversion",
    "WorkoutDomainTests/ReviewRegressionTests/testRawDayIDsRemapWithoutRepairingReferences",
    "WorkoutDomainTests/ReviewRegressionTests/testProgressAndRestUseExactExerciseAndPlanKeys",
    "WorkoutKitTests/WorkoutStartTests/testUsesInjectedIDClockAndLocalDay",
})


# Seconds. On GitHub's small Macs the slowest of 28 first boots took 121, and the slowest other simctl command 72.
BOOT_LIMIT, SIMCTL_LIMIT = 600, 300

# About one touch in ten thousand gets lost in the simulator. XCTest makes a new virtual finger for each one, and
# sometimes its first event arrives before the system knows that finger. The button then lights up, but the system
# skips the rest, so the app never hears that the finger was lifted. It logs this for every event it skips.
LOST_TOUCH = "didn't see a previous touch down or range-in event"
# More tests than this in one run are unlikely to be chance, so the run fails. A real fault must not hide behind repeats.
REPEATS = 3


def run(label, *cmd, check=True, timeout=None):
    start = time.monotonic()
    code = subprocess.run(cmd, check=check, timeout=timeout).returncode
    print(f"{label} wall {time.monotonic() - start:.2f}s")
    return code


def output(*cmd, timeout=None):
    return subprocess.check_output(cmd, text=True, timeout=timeout).strip()


def simctl(*command):
    """What simctl answers. When its service is stuck, it never does."""
    try:
        return output("xcrun", "simctl", *command, timeout=SIMCTL_LIMIT)
    except subprocess.TimeoutExpired:
        sys.exit(f"simctl {command[0]} didn't answer in {SIMCTL_LIMIT // 60} minutes. Restart CoreSimulatorService")


def problems(expected, cases):
    """Why these results aren't one pass of every expected test. Empty if they are."""
    ran = [case["id"] for case in cases]
    found = {"failed": sorted(case["id"] for case in cases if case["result"] != "Passed"),
             "did not run": sorted(set(expected) - set(ran)) if ran else ["any test"],
             "unexpected": sorted(set(ran) - set(expected)),
             "ran twice": sorted(name for name, times in Counter(ran).items() if times > 1)}
    return {kind: tests for kind, tests in found.items() if tests}


def check(label, expected, cases, code=0):
    for case in cases:
        if "first_try" in case:
            print("\n    ".join([f"REPEATED {case['id']}, because the simulator lost a touch", case["lost_touch"], *case["first_try"]]))
        if case["result"] != "Passed":
            print("\n    ".join([f"{case['result'].upper()} {case['id']}", *case["messages"]]))
    found = problems(expected, cases)
    if found:
        sys.exit("\n".join([f"{label} tests:", *(f"{len(tests)} {kind}: {', '.join(tests)}"
                                                for kind, tests in found.items())]))
    if code:
        sys.exit(f"{label} tests all passed, but the command exited with {code}")
    print(f"{label} passed {len(cases)} distinct tests")


def template():
    devices = json.loads(simctl("list", "devices", "available", "-j"))["devices"]
    override, major = os.getenv("SIMULATOR_UDID"), os.getenv("SIMULATOR_IOS")
    rows = [(runtime, d) for runtime, found in devices.items() for d in found]
    if override:
        matches = [(runtime, d) for runtime, d in rows if d["udid"] == override]
    else:
        wanted = rf"{re.escape(major)}-\d+(?:-\d+)?" if major else r"26-3(?:-\d+)?"
        phone = "iPhone 16" if major == "18" else "iPhone 17"  # The iPhone 17 came with iOS 26.
        matches = [(runtime, d) for runtime, d in rows if d["name"] == phone
                   and re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-" + wanted, runtime)]
        if major:  # The newest iOS of that version.
            matches = sorted(matches, key=lambda m: [int(n) for n in re.findall(r"\d+", m[0])])[-1:]
    if len(matches) != 1:
        sys.exit("Set SIMULATOR_UDID to one available iOS device from xcrun simctl list devices available")
    runtime, device = matches[0]
    print("Simulator UDID:", device["udid"], "on", runtime.rsplit(".", 1)[-1])
    return device["udid"], device["deviceTypeIdentifier"], runtime


def host_selection(discovered, filters):
    # Match SwiftPM's Module.Class/method names before normalizing to xUnit IDs.
    selected = set()
    for pattern in filters:
        try:
            regex = re.compile(pattern)
        except re.error as error:
            sys.exit(f"Invalid Swift filter {pattern!r}: {error}")
        matches = {name for name in discovered if regex.search(name)}
        if not matches:
            sys.exit(f"No Swift tests matched {pattern!r}")
        selected.update(matches)
    return {name.replace(".", "/", 1) for name in (selected if filters else discovered)}


def host_tests(swift, filters, path, repeat, report):
    code = run("Swift test", *swift, "--parallel", "--num-workers", "4", "--xunit-output", path,
               *(["--skip-build"] if repeat else []), *(arg for f in filters for arg in ("--filter", f)), check=False)
    if not path.exists():
        sys.exit("The Swift tests didn't build or start")
    cases = [{"id": t.get("classname").replace(".", "/") + "/" + t.get("name"),
              "result": "Failed" if len(t) else "Passed", "seconds": float(t.get("time") or 0), "messages": []}
             for t in ET.parse(path).iter("testcase")]
    expected = host_selection(output(*swift, "list", "--skip-build").splitlines(), filters)
    report["swift"] = {"expected": sorted(expected), "cases": cases}
    check("Swift", expected, cases, code)
    return expected


def discover(test, path):
    run("Simulator discovery", *test, "-enumerate-tests", "-test-enumeration-style", "flat",
        "-test-enumeration-format", "json", "-test-enumeration-output-path", path)
    results = json.loads(path.read_text())
    if results["errors"] or any(plan["disabledTests"] for plan in results["values"]):
        sys.exit(f"Check disabled tests and discovery errors in {path}")
    # Flat enumeration also lists the empty shared UI base class.
    return {row["identifier"].removesuffix("()") for plan in results["values"]
            for row in plan["enabledTests"] if row["identifier"].count("/") == 2}


def selection(discovered, host, only):
    # Xcode 26 enumeration treats a method without () differently from execution.
    # Enumerate unfiltered and check every selector against the full inventory.
    if only:
        selected = set()
        for arg in only:
            name = arg.split(":", 1)[1].removesuffix("()")
            matches = {t for t in discovered if t == name or t.startswith(name + "/")}
            if not matches:
                sys.exit(f"No tests matched {arg}")
            selected.update(matches)
        return selected
    skip = host & discovered & PURE_METHODS
    print(f"Host covered {len(skip)} pure tests omitted from simulator")
    return discovered - skip


def test_cases(node):
    """Every test in an xcresult, with its result, seconds and failure messages."""
    if node["nodeType"] == "Test Case":
        yield {"id": "/".join(node["nodeIdentifierURL"].split("/")[-3:]), "result": node.get("result", "unknown"),
               "seconds": node.get("durationInSeconds") or 0,
               "messages": [message(n) for n in descendants(node) if n["nodeType"] == "Failure Message"]}
        return
    for child in node.get("children", []):
        yield from test_cases(child)


def message(failure):
    """What failed, after its file and line. Xcode 26 puts them into the text and Xcode 27 next to it."""
    place = failure.get("sourceLocation")
    where = f"{Path(place['filePath']).name}:{place['lineNumber']}: " if place else ""
    return failure["name"] if failure["name"].startswith(where) else where + failure["name"]


def descendants(node):
    for child in node.get("children", []):
        yield child
        yield from descendants(child)


def is_ui(test):
    return test.startswith("WorkoutGuyUITests/")


def count_ui(tests):
    return sum(map(is_ui, tests))


def incomplete(host, discovered):
    ui = count_ui(discovered)
    return ui < 68 or len(host) < 390 or len(discovered) - ui < 386


def split(tests, part, parts):
    """The tests for one of several machines. The first one also has all the unit tests."""
    ui = sorted(filter(is_ui, tests))
    return set(ui[part - 1::parts]) | {t for t in tests if part == 1 and not is_ui(t)}


def build_tests(destination, folder, *settings):
    run("Cold Xcode build", "xcodebuild", "build-for-testing", "-project", "ios/WorkoutGuy.xcodeproj",
        "-scheme", "WorkoutGuy", "-destination", destination, "-derivedDataPath", folder,
        "CODE_SIGNING_ALLOWED=NO", *settings)
    return folder / "Build/Products"


def boot(udid):
    """Whether a new simulator finished starting. Now and then one hangs while it migrates its data."""
    try:
        run("Boot", "xcrun", "simctl", "bootstatus", udid, "-b", timeout=BOOT_LIMIT)
        return True
    except subprocess.TimeoutExpired:
        print(f"Simulator {udid} didn't finish starting in {BOOT_LIMIT // 60} minutes")
        return False


def delete(udid):
    """A simulator that can't be deleted doesn't change how the run went."""
    try:
        output("xcrun", "simctl", "delete", udid, timeout=SIMCTL_LIMIT)
    except subprocess.SubprocessError as error:
        print(f"Simulator {udid} is still there: {error}")


@contextmanager
def simulator(name, device_type, runtime):
    """A new simulator for one use. If it hangs in its first boot, a second one gets a try."""
    small_mac = os.getenv("SIMULATOR_SLIM") == "1"
    for _ in range(2):
        udid = simctl("create", name, device_type, runtime)
        try:
            print("Disposable simulator:", udid)
            if small_mac:
                slim.turn_off(udid)
            if boot(udid):
                # Otherwise iOS explains swipe typing on top of the first keyboard that a test opens.
                simctl("spawn", udid, "defaults", "write", "com.apple.keyboard.preferences",
                       "DidShowContinuousPathIntroduction", "-bool", "true")
                if small_mac:
                    slim.turn_off_logs(udid)
                    slim.report(udid)
                yield udid
                return
        finally:
            delete(udid)
    sys.exit("Two new simulators didn't finish starting. Restart CoreSimulatorService")


def verify(build, results, filters, only, passes=1, products=None, part=None, report=None):
    report = {} if report is None else report
    focused = bool(filters or only)
    swift = ["swift", "test", "--package-path", "ios/WorkoutKit", "--scratch-path", build / "swift"]
    device = template() if not filters or only else None
    if device:
        report["runtime"] = device[2].rsplit(".", 1)[-1]
    for index in range(1, passes + 1):
        started = time.monotonic()
        print(f"Pass {index} of {passes}")
        host = set()
        if not part and (filters or not only):
            host = host_tests(swift, filters, results / f"swift-{index}.xml", index == 2, report)
        if not device:
            return
        if index == 1:
            products = products or build_tests(f"id={device[0]}", build / "xcode")
            spec, = products.glob("*.xctestrun")
            bundle = Path(os.getenv("RESULT_BUNDLE") or results / "WorkoutGuy.xcresult").absolute()
        else:
            bundle = bundle.with_name(bundle.stem + "-2.xcresult")

        with simulator(f"{results.name}-{index}", *device[1:]) as udid:
            print("Result bundle:", bundle)
            workers = os.getenv("SIMULATOR_WORKERS", "3")
            test = ["xcodebuild", "test-without-building", "-xctestrun", spec, "-destination", f"id={udid}",
                    *(["-parallel-testing-enabled", "NO"] if workers == "1" else
                      ["-parallel-testing-enabled", "YES", "-parallel-testing-worker-count", workers]),
                    "CODE_SIGNING_ALLOWED=NO"]
            if index == 1:
                discovered = discover(test, results / "simulator.json")
                # With --part another job runs the Swift tests, and ci.py checks that these passed there.
                expected = selection(discovered, PURE_METHODS if part else host, only)
                mine = split(expected, *part) if part else expected
                report.update(discovered=sorted(discovered), expected=sorted(expected), assigned=sorted(mine))
                ui = count_ui(mine)
                print(f"Simulator {len(mine) - ui} units, {ui} UI")
                if not focused and not part and incomplete(host, discovered):
                    sys.exit("Incomplete test discovery")
                selection_flags = only or (["-only-testing:" + t for t in sorted(mine)] if part else
                                           ["-skip-testing:" + t for t in sorted(discovered - expected)])
            code, report["cases"] = test_run("Simulator tests", test, selection_flags, bundle)
            # Simulators that run in parallel are copies with logs of their own.
            lost = lost_touches(udid, bundle, report["cases"]) if workers == "1" else {}
            if lost:
                code, report["cases"] = repeat(test, bundle, report["cases"], lost)
            check("Simulator", mine, report["cases"], code)
        print(f"Pass {index} wall {time.monotonic() - started:.2f}s")


def test_run(label, test, flags, bundle):
    """Runs these tests and returns the exit code of xcodebuild with the result of every test."""
    code = run(label, *test, *flags, "-resultBundlePath", bundle, check=False)
    tree = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle))
    return code, [case for root in tree["testNodes"] for case in test_cases(root)]


def lost_touch(udid, bundle, test):
    """The line in the simulator's log that says it lost a touch while this test ran, if there is one."""
    details = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "test-details", "--path", bundle,
                                "--test-id", "test://com.apple.xcode/WorkoutGuy/" + test, timeout=SIMCTL_LIMIT))
    start, end = details["startTime"], details["startTime"] + details["durationInSeconds"]
    # The log takes whole seconds. In its first second a test only opens the app, so no other test's touch is found.
    log = output("xcrun", "simctl", "spawn", udid, "log", "show", "--start", f"@{math.ceil(start)}",
                 "--end", f"@{math.ceil(end)}", "--predicate", f'subsystem == "com.apple.BackBoard" AND eventMessage CONTAINS "{LOST_TOUCH}"',
                 timeout=SIMCTL_LIMIT)
    return next((" ".join(line.split()) for line in log.splitlines() if LOST_TOUCH in line), None)


def lost_touches(udid, bundle, cases):
    """The failed UI tests that may run once more, with the line in the log that allows it."""
    found = {}
    for case in cases:
        if case["result"] == "Failed" and is_ui(case["id"]):
            started = time.monotonic()
            try:
                line = lost_touch(udid, bundle, case["id"])
            except (subprocess.SubprocessError, LookupError, ValueError) as error:
                print(f"{case['id']} stays failed, because the simulator's log can't be read: {error!r}")
                continue
            print(f"{case['id']} failed. The simulator lost {'a' if line else 'no'} touch meanwhile. "
                  f"Reading its log took {time.monotonic() - started:.1f}s")
            if line:
                found[case["id"]] = line
    if len(found) > REPEATS:
        print(f"{len(found)} tests stay failed, although the simulator lost a touch in each. More than {REPEATS} are unlikely to be chance")
        return {}
    return found


def repeat(test, bundle, cases, lost):
    """Runs these tests once more. Their second result counts, and the first one stays in the report."""
    code, second = test_run("Repeat after a lost touch", test, ["-only-testing:" + name for name in lost],
                            bundle.with_name(bundle.stem + "-repeat.xcresult"))
    second = {case["id"]: case for case in second}
    return code, [{**second.get(case["id"], case), "first_try": case["messages"], "lost_touch": lost[case["id"]]}
                  if case["id"] in lost else case for case in cases]


def part_number(text):
    match = re.fullmatch(r"(\d+)/(\d+)", text)
    if not match or not 1 <= int(match[1]) <= int(match[2]):
        raise argparse.ArgumentTypeError("expected K/N, such as 2/5")
    return int(match[1]), int(match[2])


def parse(argv):
    parser = argparse.ArgumentParser(description=__doc__, epilog="Xcode selector: -only-testing:Target[/Class[/test]]")
    parser.add_argument("--filter", action="append", default=[], help="SwiftPM test regex")
    parser.add_argument("--passes", type=int, choices=(1, 2), default=1,
                        help="2 repeats the tests on a fresh simulator, to look for flaky ones")
    parser.add_argument("--report", type=Path, metavar="FILE", help="write what ran, and how it went, as JSON")
    split_run = parser.add_argument_group("one run on several machines (see ci.py)")
    split_run.add_argument("--build", type=Path, metavar="DIR", help="only build the app and its tests")
    split_run.add_argument("--products", type=Path, metavar="DIR", help="test this build instead of making one")
    split_run.add_argument("--part", type=part_number, metavar="K/N",
                           help="run part K of N of the simulator tests, without the Swift tests")
    args, only = parser.parse_known_args(argv)
    if any(not flag.startswith("-only-testing:") or flag == "-only-testing:" for flag in only):
        parser.error("Expected --filter REGEX or -only-testing:Target[/Class[/test]]")
    if args.part and (args.filter or only or args.passes > 1):
        parser.error("--part splits a full single pass")
    return args, only


if __name__ == "__main__":
    # VERIFY_ARGS is what somebody typed on GitHub. It never passes through a shell.
    args, only = parse(sys.argv[1:] + shlex.split(os.getenv("VERIFY_ARGS", "")))
    take_turn()
    start = time.monotonic()
    results = Path(tempfile.mkdtemp(prefix="WorkoutGuy-"))
    print("Verification results:", results)
    print(output("xcode-select", "-p"), output("xcodebuild", "-version"), output("swift", "--version"), sep="\n")
    if args.build:
        build_tests("generic/platform=iOS Simulator", args.build, "ARCHS=arm64")
    else:
        report = {"part": args.part}
        try:
            with tempfile.TemporaryDirectory(dir=results) as scratch:
                verify(Path(scratch), results, args.filter, only, args.passes, args.products, args.part, report)
        finally:
            if args.report:
                args.report.write_text(json.dumps(report, indent=1))
    print(f"Verification wall {time.monotonic() - start:.2f}s")
