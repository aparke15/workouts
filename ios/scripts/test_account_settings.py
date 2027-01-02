import contextlib
import io
import os
import plistlib
import tempfile
import unittest

import account_settings

GOOD = {
    "WorkoutSyncURL": "https://synthetic.example.com",
    "WorkoutSyncAnonKey": "sb_publishable_synthetic-1",
    "WorkoutSyncCaptcha": "YES",
    "WorkoutSyncGoogle": "YES",
    "WorkoutSyncVerificationHost": "web.example.com",
    "WorkoutSyncTurnstileSiteKey": "0x4synthetic",
    "WorkoutSyncCallbackScheme": "dev.example.app",
    "CFBundleURLTypes": [{"CFBundleURLSchemes": ["dev.example.app"]}],
}
# What the plist holds when ios/Accounts.xcconfig doesn't exist.
EMPTY = {**GOOD, "WorkoutSyncURL": "https://", **{key: "" for key in (
    "WorkoutSyncAnonKey", "WorkoutSyncCaptcha", "WorkoutSyncGoogle", "WorkoutSyncVerificationHost",
    "WorkoutSyncTurnstileSiteKey")}}


class AccountSettingsTests(unittest.TestCase):
    def build(self, info, configuration, platform):
        with tempfile.TemporaryDirectory() as folder:
            os.mkdir(os.path.join(folder, "App.app"))
            with open(os.path.join(folder, "App.app/Info.plist"), "wb") as file:
                plistlib.dump(info, file)
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                code = account_settings.main([], {
                    "CONFIGURATION": configuration, "PLATFORM_NAME": platform,
                    "TARGET_BUILD_DIR": folder, "INFOPLIST_PATH": "App.app/Info.plist"})
            return code, output.getvalue()

    def test_a_device_build_needs_every_value(self):
        for configuration in ("Release", "AppStore"):
            self.assertEqual(self.build(GOOD, configuration, "iphoneos"), (0, ""))
            code, output = self.build(EMPTY, configuration, "iphoneos")
            self.assertEqual(code, 1)
            self.assertEqual(output.count("is missing"), 6)
            self.assertIn("error: Nobody could sign in", output)
            self.assertIn("ios/Accounts.xcconfig", output)
        for key in GOOD:
            self.assertTrue(account_settings.problems({k: v for k, v in GOOD.items() if k != key}), key)

    def test_debug_and_the_simulator_build_without_them(self):
        for platform in ("iphoneos", "iphonesimulator"):
            self.assertEqual(self.build(EMPTY, "Debug", platform), (0, ""))
        code, output = self.build(EMPTY, "Release", "iphonesimulator")
        self.assertEqual(code, 0)
        self.assertIn("warning: Nobody could sign in", output)
        self.assertNotIn("error:", output)

    def test_wrong_values_are_named_but_never_printed(self):
        for key, value in [
            ("WorkoutSyncURL", "https:"), ("WorkoutSyncURL", "https://https://private.example.com"),
            ("WorkoutSyncURL", "http://private.example.com"), ("WorkoutSyncURL", "https://private.example.com/"),
            ("WorkoutSyncAnonKey", "sb_secret_private"), ("WorkoutSyncAnonKey", "eyJprivate.private.private"),
            ("WorkoutSyncCaptcha", "private"), ("WorkoutSyncCaptcha", True), ("WorkoutSyncGoogle", "private"),
            ("WorkoutSyncVerificationHost", "https://private.example.com"), ("WorkoutSyncTurnstileSiteKey", "a private"),
            ("WorkoutSyncCallbackScheme", "private"),
        ]:
            code, output = self.build({**GOOD, key: value}, "Release", "iphoneos")
            self.assertEqual(code, 1, (key, value))
            self.assertNotIn("private", output)

    def test_without_the_bot_check_its_page_is_not_needed(self):
        info = {**GOOD, "WorkoutSyncCaptcha": "NO", "WorkoutSyncVerificationHost": "", "WorkoutSyncTurnstileSiteKey": ""}
        self.assertEqual(account_settings.problems(info), [])


if __name__ == "__main__":
    unittest.main()
