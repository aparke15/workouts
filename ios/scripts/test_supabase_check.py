"""The desktop test suite never starts Supabase, Xcode or a simulator."""
import unittest
from unittest.mock import call, patch

import supabase_check


class SupabaseRunnerTests(unittest.TestCase):
    def test_host_does_not_touch_simulators(self):
        with patch.object(supabase_check, "template") as select, patch.object(
                supabase_check.subprocess, "call", return_value=0) as invoke:
            self.assertEqual(supabase_check.run(False), 0)
        select.assert_not_called()
        invoke.assert_called_once_with(["node", "scripts/ios-supabase/run.ts"])

    def test_failure_retires_only_the_fresh_device(self):
        template = ("existing", "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
                    "com.apple.CoreSimulator.SimRuntime.iOS-27-3")
        device = "CA9A3452-D1AB-42A1-AF61-84734A4B4BB4"
        with patch.object(supabase_check, "template", return_value=template), patch.object(
                supabase_check, "output", return_value=device) as create, patch.object(
                supabase_check.subprocess, "call", return_value=1) as invoke, patch.object(
                supabase_check.subprocess, "run") as execute:
            self.assertEqual(supabase_check.run(True), 1)
        create.assert_called_once_with("xcrun", "simctl", "create", "WorkoutGuy-Supabase", *template[1:])
        invoke.assert_called_once_with(["node", "scripts/ios-supabase/run.ts", device])
        self.assertEqual(execute.call_args_list, [
            call(["xcrun", "simctl", "bootstatus", device, "-b"], check=True, timeout=180),
            call(["xcrun", "simctl", "delete", device], check=True),
        ])
