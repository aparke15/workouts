"""Desktop checks for the plan and the joined report of ios-tests.yml."""
import json
import subprocess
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


def plan(tests, ios, number=0, **minutes):
    return ci.plan(tests, ios, {mac: minutes.get(f"mac{mac}", 0) for mac in range(1, ci.MACS + 1)}, number)


class PlanTests(unittest.TestCase):
    def test_everything_is_a_build_and_parts_for_each_version(self):
        jobs = plan("", "both")
        self.assertEqual([leg["ios"] for leg in jobs["builds"]], ["27", "26"])
        self.assertEqual(len(jobs["parts"]), 2 * ci.PARTS)
        self.assertEqual(jobs["focused"], [])
        self.assertEqual(jobs["reports"], ["swift", *(part["name"] for part in jobs["parts"])])
        self.assertEqual({leg["ios"] for leg in plan("", "26")["parts"]}, {"26"})

    def test_every_job_waits_for_the_mac_that_is_free_first(self):
        jobs = plan("", "27", mac2=60)
        self.assertEqual([job["mac"] for job in jobs["builds"] + jobs["parts"] + jobs["swift"]], [1, 3, 4, 1, 3, 5])
        few = plan("-only-testing:WorkoutGuyUITests", "27", mac1=5, mac2=5, mac3=5, mac5=5)
        self.assertEqual(few["focused"][0]["mac"], 4)

    def test_a_few_tests_never_wait_for_a_full_run(self):
        for number in range(5):
            queues = dict.fromkeys(range(1, ci.MACS + 1), 0)
            for _ in range(3):
                parts = ci.plan("", "both", queues, number)["parts"]
                self.assertEqual({part["mac"] for part in parts}, {1, 2, 3, 4})
            self.assertEqual(ci.plan("-only-testing:WorkoutGuyUITests", "27", queues)["focused"][0]["mac"], 5)

    def test_runs_that_start_together_use_different_macs(self):
        first = [plan("-only-testing:WorkoutGuyUITests", "27", number)["focused"][0]["mac"] for number in range(5)]
        self.assertEqual(sorted(first), [1, 2, 3, 4, 5])

    def test_the_queues_are_read_from_github(self):
        def gh(command, **_):
            jobs = {"3": ["iOS 26, part 2/4", "focused, iOS 27"], "4": ["build, iOS 27"]}.get(command[-1][-1])
            return subprocess.CompletedProcess(command, 0 if jobs else 1, json.dumps(
                {"group_members": [{"job_name": name} for name in jobs or []]}) if jobs else "Not Found")
        with patch.object(ci.subprocess, "run", gh), patch.dict(ci.os.environ, GITHUB_REPOSITORY="o/r"):
            self.assertEqual(ci.waiting(), {1: 0, 2: 0, 3: 35, 4: 5, 5: 0})

    def test_a_few_tests_take_one_job_for_each_version(self):
        jobs = plan("--filter 'testA|test B' -only-testing:WorkoutGuyUITests/TrainingTests", "both")
        self.assertEqual(jobs["reports"], ["focused-ios27", "focused-ios26"])
        self.assertEqual((jobs["builds"], jobs["parts"]), ([], []))

    def test_swift_tests_alone_need_one_job(self):
        self.assertEqual(plan("--filter testReplay", "both")["reports"], ["focused-ios27"])

    def test_other_options_stop_the_run_before_it_needs_a_mac(self):
        for tests in ("--part 1/5", "--passes 2", "--filter x --report y", "-only-testing:", "testReplay"):
            with self.subTest(tests), self.assertRaises(SystemExit), patch("sys.stderr"):
                plan(tests, "both")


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

    def report(self, files, names=None):
        with TemporaryDirectory() as folder:
            for name, content in files.items():
                (Path(folder) / f"{name}.json").write_text(json.dumps(content))
            return ci.report(Path(folder), names or list(files))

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
        self.assertIn(" --failed`\n\n- ios27-2\n", text)
        self.assertIn(f"- `{UI[1]}`", text)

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
        self.assertIn("- swift", text)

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

    def test_a_failed_swift_test_points_to_its_log(self):
        files = self.reports()
        files["swift"]["swift"]["cases"][1]["result"] = "Failed"
        text, passed, errors = self.report(files)
        self.assertFalse(passed)
        self.assertIn(f"### Swift on the Mac: failed\n\n- `{UNIT}`\n  - {ci.NO_MESSAGE}", text)
        self.assertEqual(len(errors), 1)


if __name__ == "__main__":
    unittest.main()
