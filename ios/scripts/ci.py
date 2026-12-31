"""Plans the jobs of .github/workflows/ios-tests.yml, then checks what they ran between them."""
import json
import os
from pathlib import Path
import re
import shlex
import sys

import verify

# One GitHub image per iOS version. The Xcode 27 image has no iOS 26, and an iOS 26 downloaded onto it
# shuts down partway through a run (https://github.com/actions/runner-images/issues/15374).
MACHINES = {"27": {"runner": "xcode-27", "xcode": "/Applications/Xcode_27.3.app"},
            "26": {"runner": "macos-26", "xcode": "/Applications/Xcode_26.6.app"}}
# GitHub runs at most five Macs at once for the whole account. The parts of all full runs share three of them (the
# concurrency groups of the part jobs), so a few tests don't have to wait until a full run is over.
PARTS = 3
SWIFT = "Swift on the Mac"
# SwiftPM's results only say which tests failed.
NO_MESSAGE = "The message is in the log of the job that ran it."


def plan(tests, ios):
    """The jobs of one run. A focused run builds and tests on one machine for each iOS version."""
    args, only = verify.parse(shlex.split(tests))
    if args.build or args.products or args.part or args.report or args.passes > 1:
        sys.exit("Only --filter and -only-testing: work here")
    legs = [{"ios": version, **MACHINES[version]} for version in (MACHINES if ios == "both" else [ios])]
    if args.filter or only:
        # Swift tests run on the Mac itself, so without a simulator test one job is enough.
        focused = [{**leg, "name": f"focused-ios{leg['ios']}"} for leg in (legs if only else legs[:1])]
        return {"focused": focused, "swift": [], "builds": [], "parts": [], "reports": [job["name"] for job in focused]}
    parts = [{**leg, "mac": part, "part": f"{part}/{PARTS}", "name": f"ios{leg['ios']}-{part}of{PARTS}"}
             for leg in legs for part in range(1, PARTS + 1)]
    return {"focused": [], "swift": legs[:1], "builds": legs, "parts": parts,
            "reports": ["swift", *(part["name"] for part in parts)]}


def join(reports):
    """What each platform had to run and what all its jobs ran, by platform."""
    swift = next((report["swift"] for report in reports if report.get("swift")), None)
    suites = {SWIFT: swift} if swift else {}
    for found in (report for report in reports if report.get("expected")):
        platform = "iOS " + found["runtime"].split("-", 1)[1].replace("-", ".")
        suite = suites.setdefault(platform, {"expected": set(), "discovered": set(), "cases": []})
        suite["expected"] |= set(found["expected"])
        suite["cases"] += found.get("cases", [])
        if found.get("part"):
            suite["discovered"] |= set(found["discovered"])
    host = {case["id"] for case in swift["cases"]} if swift else set()
    for suite in suites.values():
        if suite.get("discovered"):
            # As on one machine: only what ran as a Swift test may be left out of the simulator.
            suite["expected"] = verify.selection(suite["discovered"], host, [])
            suite["incomplete"] = verify.incomplete(host, suite["discovered"])
    return suites


def summary(suites, stopped):
    """A table and the tests to look at, for the run's page. No details means that everything passed."""
    table = ["| | Passed | Failed | Did not run | Time in tests |", "| --- | --- | --- | --- | --- |"]
    details = []
    for platform, suite in suites.items():
        found = verify.problems(suite["expected"], suite["cases"])
        failed, missing = found.pop("failed", []), found.get("did not run", [])
        table.append(f"| {platform} | {len(suite['cases']) - len(failed)} | {len(failed)} | {len(missing)} "
                     f"| {sum(case['seconds'] for case in suite['cases']) / 60:.0f} min |")
        if failed:
            details += ["", f"### {platform}: failed", ""]
        for case in sorted(suite["cases"], key=lambda case: case["id"]):
            if case["result"] != "Passed":
                details.append(f"- `{case['id']}` {'' if case['result'] == 'Failed' else case['result']}".rstrip())
                details += [f"  - {' '.join(message.split())}" for message in case["messages"] or [NO_MESSAGE]]
        for kind, tests in found.items():
            details += ["", f"### {platform}: {kind}", "", *(f"- `{test}`" for test in tests)]
        if suite.get("incomplete"):
            details += ["", f"### {platform}: incomplete test discovery", "", "Fewer tests than verify.py's minimum."]
    if stopped:
        details += ["", "### Jobs that stopped early", "", "Their logs say why. A failed Swift test stops a job before its "
                    "simulator tests. A cancelled job without a log never got a Mac. Repeat it: "
                    f"`gh run rerun {os.getenv('GITHUB_RUN_ID', 'RUN_ID')} --failed`", "", *(f"- {name}" for name in stopped)]
    if any(case["result"] != "Passed" for platform, suite in suites.items() if platform != SWIFT for case in suite["cases"]):
        details += ["", "The `xcresult-` artifacts have the screenshots and logs of the failures on a simulator."]
    return "\n".join([*table, *details, ""]), not details


def annotations(suites):
    """Workflow commands that show each failure on the run's page, with its line."""
    def escape(text, more=""):
        for character in "%\r\n" + more:
            text = text.replace(character, f"%{ord(character):02X}")
        return text

    for platform, suite in suites.items():
        for case in (case for case in suite["cases"] if case["result"] != "Passed"):
            target, name = case["id"].split("/", 1)
            message = " ".join((case["messages"] or [NO_MESSAGE])[0].split())
            source = re.match(r"([\w+]+\.swift):(\d+): ", message)
            # Two test targets can have a file of the same name.
            file = next((path for path in Path("ios").rglob(source[1]) if target in path.parts), None) if source else None
            where = f"file={escape(file.as_posix(), ':,')},line={source[2]}," if file else ""
            yield f"::error {where}title={escape(f'{name} on {platform}', ':,')}::{escape(message)}"


def report(folder, names):
    reports = {}
    for name in names:
        path = folder / f"{name}.json"
        reports[name] = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    # A job that got as far as choosing a simulator should also have results from it.
    stopped = [name for name, found in reports.items() if not found.get("cases" if found.get("runtime") else "swift")]
    suites = join(list(reports.values()))
    return *summary(suites, stopped), list(annotations(suites))


if __name__ == "__main__":
    if sys.argv[1:] == ["plan"]:
        for key, value in plan(os.environ["TESTS"], os.environ["IOS"]).items():
            print(f"{key}={json.dumps(value)}")
    else:
        text, passed, errors = report(Path(sys.argv[2]), json.loads(os.environ["REPORTS"]))
        print("\n".join([text, *errors]))
        if os.getenv("GITHUB_STEP_SUMMARY"):
            with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as page:
                page.write(text)
        sys.exit(0 if passed else 1)
