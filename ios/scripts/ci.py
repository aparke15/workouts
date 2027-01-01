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
            "26": {"runner": "macos-26", "xcode": "/Applications/Xcode_26.6.app"},
            "18": {"runner": "macos-15", "xcode": "/Applications/Xcode_26.3.app"}}
# GitHub runs at most five Macs at once for the whole account. Everything on every version, as for a release, takes all
# five: each version has five parts, and each Mac gets one part of every version. Everything on one version takes three,
# so other branches can still run a few tests. The concurrency groups of the part jobs hold all runs to this.
MACS, MACS_FOR_ONE = 5, 3
SWIFT = "Swift on the Mac"
# SwiftPM's results only say which tests failed.
NO_MESSAGE = "The message is in the log of the job that ran it."


def plan(tests, ios):
    """The jobs of one run. A focused run builds and tests on one machine for each iOS version.
    `reports` has the report that each job writes, with the name of that job in ios-tests.yml."""
    args, only = verify.parse(shlex.split(tests))
    if args.build or args.products or args.part or args.report or args.passes > 1:
        sys.exit("Only --filter and -only-testing: work here")
    legs = [{"ios": version, **MACHINES[version]} for version in (MACHINES if ios == "all" else [ios])]
    if args.filter or only:
        # Swift tests run on the Mac itself, so without a simulator test one job is enough.
        focused = [{**leg, "name": f"focused-ios{leg['ios']}"} for leg in (legs if only else legs[:1])]
        return {"focused": focused, "swift": [], "builds": [], "parts": [],
                "reports": {job["name"]: f"focused, iOS {job['ios']}" for job in focused}}
    macs = MACS if ios == "all" else MACS_FOR_ONE
    # A part has the same tests on every version. Its Mac changes, so a long one doesn't make one Mac finish last.
    parts = [{**leg, "mac": (part + 2 * turn) % macs + 1, "part": f"{part}/{macs}", "name": f"ios{leg['ios']}-{part}of{macs}"}
             for turn, leg in enumerate(legs) for part in range(1, macs + 1)]
    return {"focused": [], "swift": legs[:1], "builds": legs, "parts": parts,
            "reports": {"swift": f"swift, Xcode {legs[0]['ios']}",
                        **{part["name"]: f"iOS {part['ios']}, part {part['part']}" for part in parts}}}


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


def without_mac():
    """The jobs of this run that never started: GitHub cancelled them because it had no machine for them."""
    run = f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{os.environ['GITHUB_RUN_ID']}"
    jobs = json.loads(verify.output("gh", "api", f"{run}/jobs?per_page=100"))["jobs"]
    return [job["name"] for job in jobs if job["conclusion"] == "cancelled" and not job["runner_id"]]


def summary(suites, stopped, no_mac):
    """A table and the tests to look at, for the run's page. No details means that everything passed."""
    repeated = [(platform, case) for platform, suite in suites.items() for case in suite["cases"] if "first_try" in case]
    table = ["| | Passed | Failed | Did not run | Time in tests |", "| --- | --- | --- | --- | --- |"]
    details = []
    if no_mac:
        details += ["", "### GitHub had no Mac for these jobs", "",
                    "They never started. That is not a test failure. This repeats them and any job that failed: "
                    f"`gh run rerun {os.getenv('GITHUB_RUN_ID', 'RUN_ID')} --failed`", "", *(f"- {job}" for job in no_mac)]
    if stopped:
        details += ["", "### Jobs without results", "",
                    "Their logs say why. A failed Swift test stops a job before its simulator tests, and a part "
                    "doesn't run without its build.", "", *(f"- {job}" for job in stopped)]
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
            lines = [f"- `{test}`" for test in tests]
            if len(lines) > 20:  # A whole part. Folded, it doesn't bury the rest of the page.
                lines = [f"<details><summary>{len(lines)} tests</summary>", "", *lines, "", "</details>"]
            details += ["", f"### {platform}: {kind}", "", *lines]
        if suite.get("incomplete"):
            details += ["", f"### {platform}: incomplete test discovery", "", "Fewer tests than verify.py's minimum."]
    if len(repeated) > verify.REPEATS:
        details += ["", "### Too many repeats", "",
                    f"{len(repeated)} tests ran twice after a lost touch. More than {verify.REPEATS} in one run are unlikely to be chance."]
    if any(case["result"] != "Passed" for platform, suite in suites.items() if platform != SWIFT for case in suite["cases"]):
        details += ["", "The `xcresult-` artifacts have the screenshots and logs of the failures on a simulator."]
    notes = []
    if repeated:
        notes += ["", "### Repeated after a lost touch", "",
                  "These tests failed, and the simulator's log shows that it lost a touch while they ran. So they ran "
                  "once more, and the second result counts. The `xcresult-` artifacts have the recording of the first try.", ""]
    for platform, case in repeated:
        notes += [f"- `{case['id']}` on {platform}: {case['result'].lower()} the second time", f"  - `{case['lost_touch']}`",
                  *(f"  - First try: {' '.join(message.split())}" for message in case["first_try"])]
    return "\n".join([*table, *details, *notes, ""]), not details


def annotations(suites, no_mac):
    """Workflow commands that show each failure on the run's page, with its line."""
    def escape(text, more=""):
        for character in "%\r\n" + more:
            text = text.replace(character, f"%{ord(character):02X}")
        return text

    for job in no_mac:
        yield f"::error title={escape(job, ':,')} never started::GitHub had no Mac for it. That is not a test failure."
    for platform, suite in suites.items():
        for case in (case for case in suite["cases"] if case["result"] != "Passed"):
            target, name = case["id"].split("/", 1)
            message = " ".join((case["messages"] or [NO_MESSAGE])[0].split())
            source = re.match(r"([\w+]+\.swift):(\d+): ", message)
            # Two test targets can have a file of the same name.
            file = next((path for path in Path("ios").rglob(source[1]) if target in path.parts), None) if source else None
            where = f"file={escape(file.as_posix(), ':,')},line={source[2]}," if file else ""
            yield f"::error {where}title={escape(f'{name} on {platform}', ':,')}::{escape(message)}"
        for case in (case for case in suite["cases"] if "first_try" in case):
            name = case["id"].split("/", 1)[1]
            yield (f"::warning title={escape(f'{name} on {platform} ran twice', ':,')}::The simulator lost a touch "
                   f"during the first try. The second one {case['result'].lower()}.")


def report(folder, jobs, no_mac):
    reports = {}
    for name in jobs:
        path = folder / f"{name}.json"
        reports[name] = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    # A job that got as far as choosing a simulator should also have results from it.
    stopped = [jobs[name] for name, found in reports.items()
               if jobs[name] not in no_mac and not found.get("cases" if found.get("runtime") else "swift")]
    suites = join(list(reports.values()))
    return *summary(suites, stopped, no_mac), list(annotations(suites, no_mac))


if __name__ == "__main__":
    if sys.argv[1:] == ["plan"]:
        for key, value in plan(os.environ["TESTS"], os.environ["IOS"]).items():
            print(f"{key}={json.dumps(value)}")
    else:
        text, passed, errors = report(Path(sys.argv[2]), json.loads(os.environ["REPORTS"]), without_mac())
        print("\n".join([text, *errors]))
        if os.getenv("GITHUB_STEP_SUMMARY"):
            with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as page:
                page.write(text)
        sys.exit(0 if passed else 1)
