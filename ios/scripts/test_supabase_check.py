"""The desktop test suite never starts Supabase, Xcode or a simulator."""
import unittest
from unittest.mock import patch

import supabase_check


class SupabaseRunnerTests(unittest.TestCase):
    def test_host_does_not_touch_simulators(self):
        with patch.object(supabase_check, "template") as select, patch.object(
                supabase_check.subprocess, "call", return_value=0) as invoke:
            self.assertEqual(supabase_check.run(False), 0)
        select.assert_not_called()
        invoke.assert_called_once_with(["node", "scripts/ios-supabase/run.ts"])

    def test_rejects_other_platforms_before_creating_a_device(self):
        for template in [
            ("existing", "com.apple.CoreSimulator.SimDeviceType.iPad", "com.apple.CoreSimulator.SimRuntime.iOS-27-3"),
            ("existing", "com.apple.CoreSimulator.SimDeviceType.iPhone-17", "unrecognized"),
        ]:
            with self.subTest(template=template), patch.object(
                    supabase_check, "template", return_value=template), patch.object(
                    supabase_check, "new_simulator") as create, self.assertRaisesRegex(SystemExit, "iPhone simulator"):
                supabase_check.run(True)
            create.assert_not_called()

    def test_services_start_only_with_a_new_simulator(self):
        kind = "com.apple.CoreSimulator.SimDeviceType.iPhone-17", "com.apple.CoreSimulator.SimRuntime.iOS-27-3"
        with patch.object(supabase_check, "template", return_value=("existing", *kind)), patch.object(
                supabase_check, "new_simulator") as create, patch.object(
                supabase_check.subprocess, "call", return_value=1) as invoke:
            start = create.return_value.__enter__
            start.side_effect = SystemExit("Two new simulators didn't finish starting")
            with self.assertRaisesRegex(SystemExit, "Two new"):
                supabase_check.run(True)
            invoke.assert_not_called()

            start.side_effect, start.return_value = None, "new"
            self.assertEqual(supabase_check.run(True), 1)
        create.assert_called_with("WorkoutGuy-Supabase", *kind)
        invoke.assert_called_once_with(["node", "scripts/ios-supabase/run.ts", "new"])
