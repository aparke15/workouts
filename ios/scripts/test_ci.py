"""Desktop checks for the plan and the joined report of ios-tests.yml."""
import json
import re
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import ci
import verify

PURE = "WorkoutKitTests/WorkoutStartTests/testUsesInjectedIDClockAndLocalDay"
UNIT = "WorkoutKitTests/CommandTests/testRetry"
UI = [f"WorkoutGuyUITests/TrainingTests/test{letter}" for letter in "ABCDEFG"]


def case(name):
    return {"id": name, "result": "Passed", "seconds": 60, "messages": []}


class PlanTests(unittest.TestCase):
    def test_everything_is_a_build_and_parts_for_each_version(self):
        jobs = ci.plan("", "all")
        self.assertEqual([leg["ios"] for leg in jobs["builds"]], ["27", "26", "18"])
        self.assertEqual(len(jobs["parts"]), 3 * 5)
        self.assertEqual(jobs["focused"], [])
        self.assertEqual(list(jobs["reports"]), ["swift", *(part["name"] for part in jobs["parts"])])
        self.assertEqual({leg["ios"] for leg in ci.plan("", "26")["parts"]}, {"26"})

    def test_every_mac_gets_one_part_of_each_version(self):
        macs = {}
        for part in ci.plan("", "all")["parts"]:
            macs.setdefault(part["mac"], []).append((part["ios"], part["part"]))
        self.assertEqual(sorted(macs), [1, 2, 3, 4, 5])
        for mine in macs.values():
            self.assertEqual([ios for ios, _ in mine], ["27", "26", "18"])
            self.assertEqual(len({part for _, part in mine}), 3, "Not the same tests every time")

    def test_one_version_leaves_two_macs_to_a_few_tests(self):
        parts = ci.plan("", "18")["parts"]
        self.assertEqual(sorted(part["mac"] for part in parts), [1, 2, 3])
        self.assertEqual([part["part"] for part in parts], ["1/3", "2/3", "3/3"])

    def test_a_few_tests_take_one_job_for_each_version(self):
        jobs = ci.plan("--filter 'testA|test B' -only-testing:WorkoutGuyUITests/TrainingTests", "all")
        self.assertEqual(list(jobs["reports"]), ["focused-ios27", "focused-ios26", "focused-ios18"])
        self.assertEqual((jobs["builds"], jobs["parts"]), ([], []))

    def test_swift_tests_alone_need_one_job(self):
        self.assertEqual(list(ci.plan("--filter testReplay", "all")["reports"]), ["focused-ios27"])

    def test_the_report_knows_jobs_by_their_names_in_the_workflow(self):
        workflow = Path(__file__).parents[2] / ".github/workflows/ios-tests.yml"
        names = re.findall(r"^    name: (.+)", workflow.read_text(encoding="utf-8"), re.MULTILINE)
        for tests in ("", "-only-testing:WorkoutGuyUITests"):
            jobs = ci.plan(tests, "all")
            for leg in (*jobs["focused"], *jobs["swift"], *jobs["parts"]):
                filled = [re.sub(r"\$\{\{ matrix\.(\w+) \}\}", lambda key: str(leg.get(key[1])), name) for name in names]
                self.assertIn(jobs["reports"][leg.get("name", "swift")], filled)

    def test_other_options_stop_the_run_before_it_needs_a_mac(self):
        for tests in ("--part 1/5", "--passes 2", "--filter x --report y", "-only-testing:", "testReplay"):
            with self.subTest(tests), self.assertRaises(SystemExit), patch("sys.stderr"):
                ci.plan(tests, "all")


class ReportTests(unittest.TestCase):
    def setUp(self):
        quiet = patch("builtins.print")
        quiet.start()
        self.addCleanup(quiet.stop)
        few = patch.object(verify, "incomplete", return_value=False)
        self.incomplete = few.start()
        self.addCleanup(few.stop)

    def reports(self, parts=2):
        """What a passing run leaves behind."""
        tests = {PURE, UNIT, *UI}
        files = {"swift": {"swift": {"expected": [PURE, UNIT], "cases": [case(PURE), case(UNIT)]}}}
        for part in range(1, parts + 1):
            mine = verify.split(tests - {PURE}, part, parts)
            files[f"ios27-{part}"] = {"part": [part, parts], "runtime": "iOS-27-2", "discovered": sorted(tests),
                                      "expected": sorted(tests - {PURE}), "cases": [case(name) for name in sorted(mine)]}
        return files

    def fail(self, files, name, *messages):
        found, = (case for file in files.values() for case in file.get("cases", []) if case["id"] == name)
        found.update(result="Failed", messages=list(messages))

    def report(self, files, names=None, no_mac=()):
        with TemporaryDirectory() as folder:
            for name, content in files.items():
                (Path(folder) / f"{name}.json").write_text(json.dumps(content))
            return ci.report(Path(folder), {name: f"job {name}" for name in names or files}, no_mac)

    def test_parts_that_ran_everything_pass(self):
        text, passed, errors = self.report(self.reports())
        self.assertTrue(passed, text)
        self.assertIn("| iOS 27.2 | 8 | 0 | 0 | 8 min |", text)
        self.assertEqual(errors, [])

    def test_a_test_that_no_part_ran_fails_the_run(self):
        files = self.reports()
        lost = files["ios27-2"]["cases"].pop()["id"]
        text, passed, _ = self.report(files)
        self.assertFalse(passed)
        self.assertIn(f"### iOS 27.2: did not run\n\n- `{lost}`", text)

    def test_a_test_that_two_parts_ran_fails_the_run(self):
        files = self.reports()
        files["ios27-1"]["cases"].append(files["ios27-2"]["cases"][0])
        text, passed, _ = self.report(files)
        self.assertFalse(passed)
        self.assertIn("### iOS 27.2: ran twice", text)

    def test_a_job_without_results_fails_the_run(self):
        files = self.reports()
        del files["ios27-2"]
        text, passed, _ = self.report(files, ["swift", "ios27-1", "ios27-2"])
        self.assertFalse(passed)
        self.assertIn("### Jobs without results\n\nTheir logs say why.", text)
        self.assertIn("\n\n- job ios27-2\n", text)
        self.assertIn(f"- `{UI[1]}`", text)

    def test_a_job_that_github_had_no_mac_for_is_not_a_test_failure(self):
        files = self.reports()
        del files["ios27-2"]
        text, passed, errors = self.report(files, ["swift", "ios27-1", "ios27-2"], ["job ios27-2"])
        self.assertFalse(passed)
        self.assertIn("### GitHub had no Mac for these jobs\n\nThey never started. That is not a test failure.", text)
        self.assertIn(" --failed`\n\n- job ios27-2\n", text)
        self.assertNotIn("Jobs without results", text)
        self.assertEqual(errors, ["::error title=job ios27-2 never started::"
                                  "GitHub had no Mac for it. That is not a test failure."])

    def test_only_a_cancelled_job_without_a_machine_never_started(self):
        jobs = [{"name": name, "conclusion": conclusion, "runner_id": runner} for name, conclusion, runner in (
            ("passed", "success", 1), ("stopped by hand", "cancelled", 2), ("not needed", "skipped", 0),
            ("no Mac", "cancelled", 0), ("this report", None, 3))]
        with patch.object(verify, "output", return_value=json.dumps({"jobs": jobs})) as output, \
                patch.dict("os.environ", GITHUB_REPOSITORY="owner/app", GITHUB_RUN_ID="7"):
            self.assertEqual(ci.without_mac(), ["no Mac"])
        output.assert_called_once_with("gh", "api", "repos/owner/app/actions/runs/7/jobs?per_page=100")

    def test_the_missing_tests_of_a_whole_part_are_folded(self):
        tests = {f"WorkoutGuyUITests/TrainingTests/test{number}" for number in range(30)}
        text, _ = ci.summary({"iOS 27.2": {"expected": tests, "cases": [case(max(tests))]}}, [], [])
        self.assertIn("### iOS 27.2: did not run\n\n<details><summary>29 tests</summary>\n\n- `", text)

    def test_simulator_tests_that_a_failed_swift_test_prevented_are_not_forgotten(self):
        files = {"focused-ios27": {"runtime": "iOS-27-2", **self.reports()["swift"]}}
        files["focused-ios27"]["swift"]["cases"][1]["result"] = "Failed"
        text, passed, _ = self.report(files)
        self.assertFalse(passed)
        self.assertIn(f"- `{UNIT}`", text)
        self.assertIn("\n\n- job focused-ios27\n", text)
        self.assertNotIn("xcresult", text)

    def test_a_test_left_out_of_the_simulator_must_run_on_the_mac(self):
        files = self.reports()
        files["swift"]["swift"] = {"expected": [UNIT], "cases": [case(UNIT)]}
        text, passed, _ = self.report(files)
        self.assertFalse(passed)
        self.assertIn(f"### iOS 27.2: did not run\n\n- `{PURE}`", text)

    def test_parts_that_found_different_tests_fail_the_run(self):
        files = self.reports()
        files["ios27-2"]["discovered"].append("WorkoutGuyUITests/TrainingTests/testNew")
        self.assertFalse(self.report(files)[1])

    def test_a_shrunken_suite_fails_the_run(self):
        self.incomplete.return_value = True
        text, passed, _ = self.report(self.reports())
        self.assertFalse(passed)
        self.assertIn("### iOS 27.2: incomplete test discovery", text)

    def test_a_job_that_stopped_does_not_hide_the_failures_of_the_others(self):
        files = self.reports()
        files["swift"] = {}
        self.fail(files, UI[-1])
        text, passed, _ = self.report(files)
        self.assertFalse(passed)
        self.assertIn(f"### iOS 27.2: failed\n\n- `{UI[-1]}`", text)
        self.assertIn("- job swift", text)

    def test_failures_are_listed_and_point_at_the_line(self):
        files = self.reports()
        self.fail(files, UI[-1], "TrainingTests.swift:12: XCTAssertTrue failed - 100%,\nRow")
        same_name = [Path("ios/WorkoutKit/Tests/WorkoutKitTests/TrainingTests.swift"),
                     Path("ios/WorkoutGuyUITests/TrainingTests.swift")]
        with patch.object(Path, "rglob", return_value=same_name):
            text, passed, errors = self.report(files)
        self.assertFalse(passed)
        self.assertIn(f"### iOS 27.2: failed\n\n- `{UI[-1]}`\n  - TrainingTests.swift:12: XCTAssertTrue failed - 100%, Row", text)
        self.assertEqual(errors, ["::error file=ios/WorkoutGuyUITests/TrainingTests.swift,line=12,"
                                  "title=TrainingTests/testG on iOS 27.2::"
                                  "TrainingTests.swift:12: XCTAssertTrue failed - 100%25, Row"])

    def repeat(self, *cases, result="Passed"):
        """These tests ran again, because the simulator lost a touch in the first try."""
        for case in cases:
            case.update(result=result, lost_touch="backboardd: skipping event",
                        messages=["TrainingTests.swift:20: XCTAssertEqual failed"] if result == "Failed" else [],
                        first_try=["TrainingTests.swift:12: XCTAssertTrue failed"])

    def test_a_repeated_test_is_named_with_the_reason_and_its_first_try(self):
        files = self.reports()
        self.repeat(files["ios27-1"]["cases"][0])
        text, passed, warnings = self.report(files)
        self.assertTrue(passed, text)
        self.assertIn("| iOS 27.2 | 8 | 0 | 0 | 8 min |", text)
        self.assertIn(f"- `{UI[0]}` on iOS 27.2: passed the second time\n  - `backboardd: skipping event`\n"
                      "  - First try: TrainingTests.swift:12: XCTAssertTrue failed\n", text)
        self.assertEqual(warnings, ["::warning title=TrainingTests/testA on iOS 27.2 ran twice::The simulator lost a "
                                    "touch during the first try. The second one passed."])

    def test_a_test_that_fails_again_has_failed(self):
        files = self.reports()
        self.repeat(files["ios27-1"]["cases"][0], result="Failed")
        text, passed, notes = self.report(files)
        self.assertFalse(passed)
        self.assertIn(f"### iOS 27.2: failed\n\n- `{UI[0]}`\n  - TrainingTests.swift:20: XCTAssertEqual failed", text)
        self.assertIn(f"- `{UI[0]}` on iOS 27.2: failed the second time", text)
        self.assertEqual([note.split(" ")[0] for note in notes], ["::error", "::warning"])

    def test_more_than_three_repeats_in_all_parts_and_versions_fail_the_run(self):
        files = self.reports()
        files["ios26-1"] = {**files["ios27-1"], "part": [1, 1], "runtime": "iOS-26-5", "cases": [case(t) for t in (UNIT, *UI)]}
        self.repeat(*files["ios27-1"]["cases"][:2], files["ios27-2"]["cases"][0])
        self.assertTrue(self.report(files)[1])
        self.repeat(files["ios26-1"]["cases"][-1])
        text, passed, _ = self.report(files)
        self.assertFalse(passed)
        self.assertIn("### Too many repeats\n\n4 tests ran twice after a lost touch.", text)

    def test_a_failed_swift_test_points_to_its_log(self):
        files = self.reports()
        files["swift"]["swift"]["cases"][1]["result"] = "Failed"
        text, passed, errors = self.report(files)
        self.assertFalse(passed)
        self.assertIn(f"### Swift on the Mac: failed\n\n- `{UNIT}`\n  - {ci.NO_MESSAGE}", text)
        self.assertEqual(len(errors), 1)


if __name__ == "__main__":
    unittest.main()
