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
PARTS = 5  # GitHub runs at most five Macs at once for one account.


def plan(tests, ios):
    """The jobs of one run. A focused run builds and tests on one machine for each iOS version."""
    args, only = verify.parse(shlex.split(tests))
    if args.build or args.products or args.part or args.report or args.passes > 1:
        sys.exit("Only --filter and -only-testing: work here")
    legs = [{"ios": version, **MACHINES[version]} for version in (MACHINES if ios == "both" else [ios])]
    if args.filter or only:
        # Swift tests run on the Mac itself, so without a simulator test one job is enough.
        jobs = {"focused": [{**leg, "name": f"focused-ios{leg['ios']}"} for leg in (legs if only else legs[:1])]}
    else:
        jobs = {"builds": legs, "parts": [
            {**leg, "part": f"{part}/{PARTS}", "name": f"ios{leg['ios']}-{part}of{PARTS}"}
            for part in range(1, PARTS + 1) for leg in legs]}
    names = [job["name"] for job in jobs.get("focused") or [{"name": "swift"}, *jobs["parts"]]]
    return {"focused": [], "builds": [], "parts": [], **jobs, "reports": names}


def join(reports):
    """The tests each platform had to run and the results from all its jobs, by platform."""
    suites, discovered = {}, {}
    for report in reports:
        if report.get("swift"):
            suites["Swift on the Mac"] = report["swift"]
        if report.get("expected"):
            platform = "iOS " + report["runtime"].split("-", 1)[1].replace("-", ".")
            suite = suites.setdefault(platform, {"expected": report["expected"], "cases": []})
            suite["cases"] = suite["cases"] + report.get("cases", [])
            if report.get("part"):
                discovered.setdefault(platform, set()).update(report["discovered"])
    host = {case["id"] for case in suites.get("Swift on the Mac", {"cases": []})["cases"]}
    for platform, tests in discovered.items():
        # As on one machine: only tests that ran as Swift tests may be left out of the simulator.
        suites[platform]["expected"] = verify.selection(tests, host, [])
        verify.check_inventory(host, tests)
    return suites


def summary(suites, stopped):
    """A table and the tests to look at, for the run's page. Also whether everything passed."""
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
                details += [f"  - {' '.join(message.split())}" for message in case["messages"]]
        for kind, tests in found.items():
            details += ["", f"### {platform}: {kind}", "", *(f"- `{test}`" for test in tests)]
    if stopped:
        details += ["", "### Jobs without results", "", "Their logs say why.", "", *(f"- {name}" for name in stopped)]
    return "\n".join([*table, *details, ""]), not details


def annotations(suites):
    """Workflow commands that show each failure on the run's page and in the diff."""
    def escape(text, more=""):
        for character in "%\r\n" + more:
            text = text.replace(character, f"%{ord(character):02X}")
        return text

    for platform, suite in suites.items():
        for case in suite["cases"]:
            if case["result"] == "Passed":
                continue
            message = " ".join((case["messages"] or [case["result"]])[0].split())
            source = re.match(r"([\w+]+\.swift):(\d+): ", message)
            file = next(Path("ios").rglob(source[1]), None) if source else None
            where = f"file={escape(file.as_posix(), ':,')},line={source[2]}," if file else ""
            title = escape(f"{case['id'].split('/', 1)[1]} on {platform}", ":,")
            yield f"::error {where}title={title}::{escape(message)}"


def report(folder, names):
    reports = {}
    for name in names:
        path = folder / f"{name}.json"
        reports[name] = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    stopped = [name for name, found in reports.items() if not (found.get("cases") or found.get("swift"))]
    suites = join(reports.values())
    text, passed = summary(suites, stopped)
    return text, passed, list(annotations(suites))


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
