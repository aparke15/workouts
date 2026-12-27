"""One isolated XCTest pass, full or focused. See ios/README.md."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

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


def run(label, *cmd):
    start = time.monotonic()
    subprocess.run(cmd, check=True)
    print(f"{label} wall {time.monotonic() - start:.2f}s")


def output(*cmd):
    return subprocess.check_output(cmd, text=True).strip()


def check(label, expected, passed):
    actual = set(passed)
    if not actual or actual != expected or len(actual) != len(passed):
        sys.exit(f"{label} missing {sorted(expected - actual)}, unexpected {sorted(actual - expected)}, "
                 f"duplicates {len(passed) - len(actual)}")
    print(f"{label} passed {len(actual)} distinct tests")


def template():
    devices = json.loads(output("xcrun", "simctl", "list", "devices", "available", "-j"))["devices"]
    override = os.getenv("SIMULATOR_UDID")
    matches = [(runtime, d) for runtime, rows in devices.items() for d in rows
               if (d["udid"] == override if override else d["name"] == "iPhone 17"
                   and re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-26-3(?:-\d+)?", runtime))]
    if len(matches) != 1:
        sys.exit("Set SIMULATOR_UDID to one available iOS device from xcrun simctl list devices available")
    runtime, device = matches[0]
    print("Simulator UDID:", device["udid"])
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


def host_tests(swift, filters, path, repeat):
    run("Swift test", *swift, "--parallel", "--num-workers", "4", "--xunit-output", path,
        *(["--skip-build"] if repeat else []), *(arg for f in filters for arg in ("--filter", f)))
    passed = [t.get("classname").replace(".", "/") + "/" + t.get("name")
              for t in ET.parse(path).iter("testcase") if not len(t)]
    expected = host_selection(output(*swift, "list", "--skip-build").splitlines(), filters)
    check("Swift", expected, passed)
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


def passed_cases(node):
    if node["nodeType"] == "Test Case" and node["result"] == "Passed":
        yield "/".join(node["nodeIdentifierURL"].split("/")[-3:])
    for child in node.get("children", []):
        yield from passed_cases(child)


def verify(build, results, filters, only, passes=1):
    focused = bool(filters or only)
    swift = ["swift", "test", "--package-path", "ios/WorkoutKit", "--scratch-path", build / "swift"]
    device = template() if not filters or only else None
    for index in range(1, passes + 1):
        started = time.monotonic()
        print(f"Pass {index} of {passes}")
        host = set()
        if filters or not only:
            host = host_tests(swift, filters, results / f"swift-{index}.xml", index == 2)
        if not device:
            return
        if index == 1:
            run("Cold Xcode build", "xcodebuild", "build-for-testing", "-project", "ios/WorkoutGuy.xcodeproj",
                "-scheme", "WorkoutGuy", "-destination", f"id={device[0]}",
                "-derivedDataPath", build / "xcode", "CODE_SIGNING_ALLOWED=NO")
            spec, = (build / "xcode/Build/Products").glob("*.xctestrun")
            bundle = Path(os.getenv("RESULT_BUNDLE") or results / "WorkoutGuy.xcresult").absolute()
        else:
            bundle = bundle.with_name(bundle.stem + "-2.xcresult")

        udid = output("xcrun", "simctl", "create", f"{results.name}-{index}", *device[1:])
        try:
            print("Disposable simulator:", udid, "Result bundle:", bundle)
            run("Boot", "xcrun", "simctl", "bootstatus", udid, "-b")
            test = ["xcodebuild", "test-without-building", "-xctestrun", spec, "-destination", f"id={udid}",
                    "-parallel-testing-enabled", "YES", "-parallel-testing-worker-count", "3",
                    "CODE_SIGNING_ALLOWED=NO"]
            if index == 1:
                discovered = discover(test, results / "simulator.json")
                expected = selection(discovered, host, only)
                ui = sum(t.startswith("WorkoutGuyUITests/") for t in expected)
                print(f"Simulator {len(expected)-ui} units, {ui} UI")
                if not focused and (ui < 68 or len(host) < 390 or len(discovered) - ui < 386):
                    sys.exit("Incomplete test discovery")
                selection_flags = only or ["-skip-testing:" + t for t in sorted(discovered - expected)]
            run("Simulator tests", *test, *selection_flags,
                "-resultBundlePath", bundle)
            tree = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle))
            check("Simulator", expected, [t for root in tree["testNodes"] for t in passed_cases(root)])
        finally:
            subprocess.run(["xcrun", "simctl", "delete", udid], check=True)
        print(f"Pass {index} wall {time.monotonic() - started:.2f}s")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, epilog="Xcode selector: -only-testing:Target[/Class[/test]]")
    parser.add_argument("--filter", action="append", default=[], help="SwiftPM test regex")
    parser.add_argument("--passes", type=int, choices=(1, 2), default=1,
                        help="2 repeats the tests on a fresh simulator, to look for flaky ones")
    args, only = parser.parse_known_args()
    if any(not flag.startswith("-only-testing:") or flag == "-only-testing:" for flag in only):
        parser.error("Expected --filter REGEX or -only-testing:Target[/Class[/test]]")
    take_turn()
    start = time.monotonic()
    results = Path(tempfile.mkdtemp(prefix="WorkoutGuy-"))
    print("Verification results:", results)
    print(output("xcode-select", "-p"), output("xcodebuild", "-version"), output("swift", "--version"), sep="\n")
    with tempfile.TemporaryDirectory(dir=results) as scratch:
        verify(Path(scratch), results, args.filter, only, args.passes)
    print(f"Verification wall {time.monotonic() - start:.2f}s")
