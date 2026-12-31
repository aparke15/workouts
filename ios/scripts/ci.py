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
# The oldest iOS the app supports only gets a selection. The others get every test.
OLDEST, SELECTION = "18", Path(__file__).with_name("ios18-tests.txt")
# GitHub runs at most five Macs at once for the whole account. The parts of all full runs share three of them (the
# concurrency groups of the part jobs), so a few tests don't have to wait until a full run is over.
PARTS = 3
SWIFT = "Swift on the Mac"
# SwiftPM's results only say which tests failed.
NO_MESSAGE = "The message is in the log of the job that ran it."


def plan(tests, ios):
    """The jobs of one run. A few tests are built and run on one machine for each iOS version.
    `reports` has the report that each job writes, with the name of that job in ios-tests.yml."""
    args, only = verify.parse(shlex.split(tests))
    if args.build or args.products or args.part or args.report or args.passes > 1:
        sys.exit("Only --filter and -only-testing: work here")
    versions, everything = ["27", "26"] if ios == "both" else [ios], not (args.filter or only)
    if everything:
        few = {OLDEST: SELECTION.read_text(encoding="utf-8")} if ios in ("both", OLDEST) else {}
    else:
        # Swift tests run on the Mac itself, so without a simulator test one job is enough.
        few = dict.fromkeys(versions if only else versions[:1], tests)
    focused = [{"ios": version, **MACHINES[version], "name": f"focused-ios{version}", "tests": chosen}
               for version, chosen in few.items()]
    legs = [{"ios": version, **MACHINES[version]} for version in versions if everything and version != OLDEST]
    parts = [{**leg, "mac": part, "part": f"{part}/{PARTS}", "name": f"ios{leg['ios']}-{part}of{PARTS}"}
             for leg in legs for part in range(1, PARTS + 1)]
    return {"focused": focused, "swift": legs[:1], "builds": legs, "parts": parts,
            "reports": {**{job["name"]: f"focused, iOS {job['ios']}" for job in focused},
                        **{"swift": f"swift, Xcode {leg['ios']}" for leg in legs[:1]},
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
    if any(case["result"] != "Passed" for platform, suite in suites.items() if platform != SWIFT for case in suite["cases"]):
        details += ["", "The `xcresult-` artifacts have the screenshots and logs of the failures on a simulator."]
    return "\n".join([*table, *details, ""]), not details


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
