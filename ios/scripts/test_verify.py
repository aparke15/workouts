"""Desktop regression checks for the native verification runner."""
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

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
        with TemporaryDirectory() as folder, patch.object(verify, "run"), patch.object(
                verify, "output", return_value="\n".join(self.names)):
            xml = Path(folder) / "results.xml"
            xml.write_text('<testsuite><testcase classname="Kit.Store" name="testSave"/></testsuite>')
            with self.assertRaisesRegex(SystemExit, "testSaveAgain"):
                verify.host_tests(["swift", "test"], ["Store/"], xml, False)

    def test_only_named_host_passes_can_be_skipped(self):
        keep = {"WorkoutDomainTests/RuleTests/testNewIntegration",
                "WorkoutDomainTests/RuleTests/testGeneratedGoalsAgainstRecommendationJourney"}
        pure = "WorkoutDomainTests/RuleTests/testIntervalBoundariesAndFinalRest"
        all_tests = keep | {pure}
        self.assertEqual(verify.selection(all_tests, all_tests, []), keep)
        self.assertEqual(verify.selection(all_tests, keep, []), all_tests)


if __name__ == "__main__":
    unittest.main()
