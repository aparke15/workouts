"""Desktop regression checks for the native verification runner."""
import json
import plistlib
import unittest
from contextlib import nullcontext, redirect_stdout
from io import StringIO
from pathlib import Path
from subprocess import CalledProcessError, TimeoutExpired
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import patch

import slim
import verify


class VerificationTests(unittest.TestCase):
    names = ["Kit.Store/testSave", "Kit.Store/testSaveAgain", "Kit.Clock/testTick"]

    def test_overlapping_filters_and_full_discovery(self):
        self.assertEqual(verify.host_selection(self.names, ["Store/", "Save$"]),
                         {"Kit/Store/testSave", "Kit/Store/testSaveAgain"})
        self.assertEqual(len(verify.host_selection(self.names, [])), 3)

    def test_one_valid_filter_cannot_hide_a_typo(self):
        with self.assertRaisesRegex(SystemExit, "typo"):
            verify.host_selection(self.names, ["Store/", "typo"])

    def test_partial_xml_cannot_define_the_expected_set(self):
        with TemporaryDirectory() as folder, patch.object(verify, "run", return_value=0), patch.object(
                verify, "output", return_value="\n".join(self.names)):
            xml = Path(folder) / "results.xml"
            xml.write_text('<testsuite><testcase classname="Kit.Store" name="testSave"/></testsuite>')
            with self.assertRaisesRegex(SystemExit, "1 did not run: Kit/Store/testSaveAgain"):
                verify.host_tests(["swift", "test"], ["Store/"], xml, False, {})

    def test_only_named_host_passes_can_be_skipped(self):
        keep = {"WorkoutDomainTests/RuleTests/testNewIntegration",
                "WorkoutDomainTests/RuleTests/testGeneratedGoalsAgainstRecommendationJourney"}
        pure = "WorkoutDomainTests/RuleTests/testIntervalBoundariesAndFinalRest"
        all_tests = keep | {pure}
        self.assertEqual(verify.selection(all_tests, all_tests, []), keep)
        self.assertEqual(verify.selection(all_tests, keep, []), all_tests)

    def test_every_way_a_result_can_fall_short(self):
        def case(name, result="Passed"):
            return {"id": name, "result": result, "messages": []}
        self.assertEqual(verify.problems({"a", "b"}, [case("a"), case("b")]), {})
        self.assertEqual(verify.problems({"a", "b", "c"}, [case("a", "Failed"), case("b", "Skipped"), case("d"), case("d")]),
                         {"failed": ["a", "b"], "did not run": ["c"], "unexpected": ["d"], "ran twice": ["d"]})
        self.assertEqual(verify.problems(set(), []), {"did not run": ["any test"]})
        with self.assertRaisesRegex(SystemExit, "exited with 65"):
            verify.check("Simulator", {"a"}, [case("a")], 65)

    def test_results_come_from_the_whole_tree(self):
        test = {"nodeType": "Test Case", "result": "Failed", "durationInSeconds": 2.5,
                "nodeIdentifierURL": "test://com.apple.xcode/WorkoutGuy/WorkoutGuyUITests/TrainingTests/testRest",
                "children": [{"nodeType": "Test Case Run", "name": "iPhone 17", "children": [
                    {"nodeType": "Failure Message", "name": "TrainingTests.swift:9: XCTAssertTrue failed"},
                    {"nodeType": "Failure Message", "name": "XCTAssertEqual failed", "sourceLocation": {
                        "filePath": "/Users/runner/ios/WorkoutGuyUITests/UITestCase.swift", "lineNumber": 41}}]}]}
        tree = {"nodeType": "Test Plan", "children": [{"nodeType": "UI test bundle", "children": [test]}]}
        self.assertEqual(list(verify.test_cases(tree)), [
            {"id": "WorkoutGuyUITests/TrainingTests/testRest", "result": "Failed", "seconds": 2.5,
             "messages": ["TrainingTests.swift:9: XCTAssertTrue failed", "UITestCase.swift:41: XCTAssertEqual failed"]}])

    def test_parts_cover_every_test_once(self):
        tests = {f"WorkoutGuyUITests/A/test{n}" for n in range(17)} | {"WorkoutKitTests/B/testUnit"}
        parts = [verify.split(tests, part, 5) for part in range(1, 6)]
        self.assertEqual(sorted(test for part in parts for test in part), sorted(tests))
        self.assertLessEqual(max(map(verify.count_ui, parts)) - min(map(verify.count_ui, parts)), 1)

    def simulators(self, *names, **settings):
        found = {f"com.apple.CoreSimulator.SimRuntime.iOS-{name}":
                 [{"udid": f"{name}-{phone}", "name": phone, "deviceTypeIdentifier": phone}
                  for phone in ("iPhone 16", "iPhone 17", "iPhone Air")] for name in names}
        with patch.object(verify, "output", return_value=json.dumps({"devices": found})), patch.dict(
                verify.os.environ, settings), patch("builtins.print"):
            return verify.template()[0]

    def test_the_simulator_is_the_pinned_one_or_the_newest_of_a_version(self):
        self.assertEqual(self.simulators("26-2", "26-3-1", "27-0"), "26-3-1-iPhone 17")
        self.assertEqual(self.simulators("26-2", "26-10", "26-9", "27-0", SIMULATOR_IOS="26"), "26-10-iPhone 17")
        self.assertEqual(self.simulators("18-5", "18-6", "26-3", SIMULATOR_IOS="18"), "18-6-iPhone 16")
        self.assertEqual(self.simulators("26-3", SIMULATOR_UDID="26-3-iPhone Air"), "26-3-iPhone Air")
        with self.assertRaisesRegex(SystemExit, "SIMULATOR_UDID"):
            self.simulators("26-3", SIMULATOR_IOS="27")

    def test_a_slim_simulator_keeps_the_services_that_tests_need(self):
        with TemporaryDirectory() as root:
            slim.turn_off("ID", Path(root))
            store = Path(root) / "com.apple.CoreSimulator.SimDevice.ID/disabled.plist"
            off = {name.removeprefix("com.apple.") for name, value in plistlib.loads(store.read_bytes()).items() if value}
        self.assertTrue({"chronod", "suggestd", "cloudd"} <= off)
        files = {"bird", "searchd", "corespotlightservice"}
        # simslim found that without these a simulator hangs, leaks memory or starts apps slowly.
        fragile = {"assistantd", "biomed", "biomesyncd", "gamed", "routined", "sharingd"}
        self.assertFalse((files | fragile) & off)

    def use_a_simulator(self, *stuck, tests=lambda: None):
        """What happens, step by step, on a Mac where these simctl commands never end. Also the log."""
        steps, new, log = [], iter("AB"), StringIO()

        def answer(command, timeout=None, **_):
            udid = next(new) if command[2] == "create" else command[3]
            steps.append(f"{command[2]} {udid}")
            if steps[-1] in stuck:
                self.assertIsNotNone(timeout, f"{steps[-1]} would never end")
                raise TimeoutExpired(command, timeout)
            return udid

        def run(command, **settings):
            answer(command, **settings)
            return SimpleNamespace(returncode=0)

        with patch.object(verify.subprocess, "check_output", answer), patch.object(
                verify.subprocess, "run", run), patch.dict(verify.os.environ, SIMULATOR_SLIM="0"), redirect_stdout(log):
            try:
                with verify.simulator("Test", "iPhone 17", "iOS 26") as udid:
                    steps.append(f"test on {udid}")
                    tests()
            except SystemExit as end:
                steps.append(end.code)
        return steps, log.getvalue()

    def test_a_simulator_that_hangs_is_replaced_once(self):
        steps, _ = self.use_a_simulator()
        self.assertEqual(steps, ["create A", "bootstatus A", "spawn A", "test on A", "delete A"])
        steps, log = self.use_a_simulator("bootstatus A")
        self.assertEqual(steps, ["create A", "bootstatus A", "delete A", "create B", "bootstatus B", "spawn B", "test on B", "delete B"])
        self.assertIn("Simulator A didn't finish starting in 10 minutes", log)
        steps, _ = self.use_a_simulator("bootstatus A", "bootstatus B")
        self.assertEqual(steps, ["create A", "bootstatus A", "delete A", "create B", "bootstatus B", "delete B",
                                 "Two new simulators didn't finish starting. Restart CoreSimulatorService"])

    def test_a_stuck_simctl_ends_the_run(self):
        steps, log = self.use_a_simulator("bootstatus A", "delete A", "create B")
        self.assertEqual(steps, ["create A", "bootstatus A", "delete A", "create B",
                                 "simctl create didn't answer in 5 minutes. Restart CoreSimulatorService"])
        self.assertIn("Simulator A is still there", log)

    def test_a_stuck_delete_keeps_the_result_of_the_tests(self):
        def fail():
            raise SystemExit("1 failed")
        steps, _ = self.use_a_simulator("delete A", tests=fail)
        self.assertEqual(steps, ["create A", "bootstatus A", "spawn A", "test on A", "delete A", "1 failed"])
        self.assertEqual(self.use_a_simulator("delete A")[0], ["create A", "bootstatus A", "spawn A", "test on A", "delete A"])

    def passes(self, *extra):
        with TemporaryDirectory() as folder, patch.object(verify, "run", return_value=0) as run, patch.object(
                verify, "host_tests", return_value={"host"}), patch.object(
                verify, "template", return_value=("id", "type", "runtime")), patch.object(
                verify, "discover", return_value={"WorkoutGuyUITests/A/b"}), patch.object(
                verify, "selection", return_value={"WorkoutGuyUITests/A/b"}), patch.object(
                verify, "check"), patch.object(
                verify, "output", return_value='{"testNodes": []}'), patch.dict(
                verify.os.environ, SIMULATOR_SLIM="0"):
            build = Path(folder)
            (build / "xcode/Build/Products").mkdir(parents=True)
            (build / "xcode/Build/Products/App.xctestrun").touch()
            verify.verify(build, build, [], ["-only-testing:WorkoutGuyUITests"], *extra)
            return [call.args[0] for call in run.call_args_list].count("Simulator tests")

    def test_a_second_pass_only_on_request(self):
        self.assertEqual(self.passes(), 1)
        self.assertEqual(self.passes(2), 2)


class LostTouchTests(unittest.TestCase):
    """Six UI tests run, and some fail. What the simulator logged meanwhile decides whether they run again."""
    TESTS = [f"WorkoutGuyUITests/TrainingTests/test{letter}" for letter in "ABCDEF"]
    LOST = "backboardd: [com.apple.BackBoard:TouchEvents] didn't see a previous touch down or range-in event for pathIndex:2; skipping event"

    def run_tests(self, *failed, log, again=(), simulators="1"):
        """`log` has what `log show` prints about the time of each test, or the error it ends with. `again` fail twice."""
        bundles, prints = [], StringIO()

        def run(label, *command, check):
            first = not bundles
            tests = self.TESTS if first else [part.split(":", 1)[1] for part in command if str(part).startswith("-only-testing:")]
            bad = failed if first else again
            bundles.append((command[-1].name, tests, [{
                "nodeType": "Test Case", "nodeIdentifierURL": "test://com.apple.xcode/WorkoutGuy/" + test, "durationInSeconds": 50.5,
                "result": "Failed" if test[-1] in bad else "Passed", "children": [
                    {"nodeType": "Failure Message", "name": f"{'first' if first else 'second'} try"}] if test[-1] in bad else []}
                for test in tests]))
            return 65 if set(bad) & {test[-1] for test in tests} else 0

        def output(*command, timeout=None):
            if "tests" in command:
                return json.dumps({"testNodes": next(nodes for name, _, nodes in bundles if name == command[-1].name)})
            self.assertIsNotNone(timeout, "This could hang")
            if "test-details" in command:
                self.assertEqual(command[command.index("--path") + 1].name, "WorkoutGuy.xcresult")
                return json.dumps({"startTime": 1000.25 * (1 + self.TESTS.index(command[-1].split("WorkoutGuy/", 1)[1])),
                                   "durationInSeconds": 50.5})
            self.assertEqual(command[:6], ("xcrun", "simctl", "spawn", "A", "log", "show"))
            start, end = (int(command[command.index(key) + 1].removeprefix("@")) for key in ("--start", "--end"))
            self.assertIn(end - start, (50, 51))
            answer = log.get(self.TESTS[start // 1000 - 1][-1], "")
            if isinstance(answer, Exception):
                raise answer
            return answer

        report = {}
        with TemporaryDirectory() as folder, patch.object(verify, "run", run), patch.object(
                verify, "output", output), patch.object(verify, "template", return_value=("A", "type", "iOS-27-2")), patch.object(
                verify, "discover", return_value=set(self.TESTS)), patch.object(
                verify, "simulator", return_value=nullcontext("A")), patch.dict(
                verify.os.environ, RESULT_BUNDLE="WorkoutGuy.xcresult", SIMULATOR_WORKERS=simulators), redirect_stdout(prints):
            products = Path(folder)
            (products / "App.xctestrun").touch()
            try:
                verify.verify(products, products, [], ["-only-testing:WorkoutGuyUITests"], products=products, report=report)
                red = None
            except SystemExit as end:
                red = end.code
        self.assertEqual([case["id"] for case in report["cases"]], self.TESTS)
        repeated = {case["id"][-1]: case for case in report["cases"] if "first_try" in case}
        self.assertEqual([test[-1] for test in bundles[1][1]] if bundles[1:] else [], list(repeated))
        return red, repeated, prints.getvalue()

    def test_a_test_that_lost_a_touch_runs_once_more(self):
        red, repeated, log = self.run_tests("B", log={"B": f"Timestamp\n2027-01-01   {self.LOST}\n" * 2})
        self.assertIsNone(red)
        self.assertEqual(repeated["B"]["lost_touch"], f"2027-01-01 {self.LOST}")
        self.assertEqual((repeated["B"]["result"], repeated["B"]["first_try"]), ("Passed", ["first try"]))
        self.assertIn(f"REPEATED {self.TESTS[1]}, because the simulator lost a touch\n    2027-01-01 {self.LOST}\n    first try\n", log)

    def test_a_test_that_fails_again_has_failed(self):
        red, repeated, _ = self.run_tests("B", "C", log={"B": self.LOST, "C": self.LOST}, again="C")
        self.assertIn(f"1 failed: {self.TESTS[2]}", red)
        self.assertEqual((repeated["C"]["result"], repeated["C"]["messages"]), ("Failed", ["second try"]))
        self.assertEqual(repeated["B"]["result"], "Passed")

    def test_a_failure_without_a_lost_touch_is_not_repeated(self):
        red, repeated, log = self.run_tests("B", "C", log={"A": self.LOST, "C": self.LOST, "D": self.LOST})
        self.assertIn(f"1 failed: {self.TESTS[1]}", red)
        self.assertEqual(list(repeated), ["C"])
        self.assertIn(f"{self.TESTS[1]} failed. The simulator lost no touch meanwhile.", log)

    def test_a_log_that_cant_be_read_repeats_nothing(self):
        for error in (TimeoutExpired("log", 300), CalledProcessError(1, "log")):
            red, repeated, log = self.run_tests("B", log={"B": error})
            self.assertIn(f"1 failed: {self.TESTS[1]}", red)
            self.assertEqual(repeated, {})
            self.assertIn("the simulator's log can't be read", log)

    def test_simulators_in_parallel_repeat_nothing(self):
        red, repeated, _ = self.run_tests("B", log={"B": self.LOST}, simulators="3")
        self.assertIn(f"1 failed: {self.TESTS[1]}", red)
        self.assertEqual(repeated, {})

    def test_more_than_three_lost_touches_repeat_nothing(self):
        self.assertIsNone(self.run_tests(*"ABC", log=dict.fromkeys("ABC", self.LOST))[0])
        red, repeated, log = self.run_tests(*"ABCD", log=dict.fromkeys("ABCD", self.LOST))
        self.assertIn("4 failed", red)
        self.assertEqual(repeated, {})
        self.assertIn("4 tests stay failed, although the simulator lost a touch in each", log)


if __name__ == "__main__":
    unittest.main()
