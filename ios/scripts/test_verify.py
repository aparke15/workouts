"""Desktop regression checks for the native verification runner."""
import json
import plistlib
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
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
                  for phone in ("iPhone 17", "iPhone Air")] for name in names}
        with patch.object(verify, "output", return_value=json.dumps({"devices": found})), patch.dict(
                verify.os.environ, settings), patch("builtins.print"):
            return verify.template()[0]

    def test_the_simulator_is_the_pinned_one_or_the_newest_of_a_version(self):
        self.assertEqual(self.simulators("26-2", "26-3-1", "27-0"), "26-3-1-iPhone 17")
        self.assertEqual(self.simulators("26-2", "26-10", "26-9", "27-0", SIMULATOR_IOS="26"), "26-10-iPhone 17")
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

    def passes(self, *extra):
        with TemporaryDirectory() as folder, patch.object(verify, "run", return_value=0) as run, patch.object(
                verify, "host_tests", return_value={"host"}), patch.object(
                verify, "template", return_value=("id", "type", "runtime")), patch.object(
                verify, "discover", return_value={"WorkoutGuyUITests/A/b"}), patch.object(
                verify, "selection", return_value={"WorkoutGuyUITests/A/b"}), patch.object(
                verify, "check"), patch.object(
                verify, "output", return_value='{"testNodes": []}'), patch.object(
                verify.subprocess, "run"), patch.dict(verify.os.environ, SIMULATOR_SLIM="0"):
            build = Path(folder)
            (build / "xcode/Build/Products").mkdir(parents=True)
            (build / "xcode/Build/Products/App.xctestrun").touch()
            verify.verify(build, build, [], ["-only-testing:WorkoutGuyUITests"], *extra)
            return [call.args[0] for call in run.call_args_list].count("Simulator tests")

    def test_a_second_pass_only_on_request(self):
        self.assertEqual(self.passes(), 1)
        self.assertEqual(self.passes(2), 2)


if __name__ == "__main__":
    unittest.main()
