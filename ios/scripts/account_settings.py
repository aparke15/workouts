#!/usr/bin/env python3
"""Checks that a built app can sign in (ios/docs/account-settings.md).

    account_settings.py path/to/WorkoutGuy.app    check a finished app
    account_settings.py                           run by Xcode, as the app's last build phase

Names what is wrong and never prints a value. In Xcode, a Release or AppStore build for a device fails.
In the simulator it only warns, and Debug isn't checked: neither ever reaches a person's phone as a release.
"""
import os
import plistlib
import re
import sys

HOST = r"(?=.{1,253}\Z)[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+"
HELP = "Copy ios/Accounts.example.xcconfig to ios/Accounts.xcconfig and fill it in. See ios/docs/account-settings.md."


def problems(info):
    """What stops the app with this Info.plist from signing people in, by build setting."""
    found = []

    def need(key, setting, pattern, wanted):
        value = info.get(key)
        if not isinstance(value, str) or not re.fullmatch(pattern, value):
            missing = value in (None, "", "https://")
            found.append(f"{setting} {'is missing' if missing else 'is not ' + wanted}")

    need("WorkoutSyncURL", "WORKOUT_SYNC_HOST", "https://" + HOST, "a host name without https://")
    need("WorkoutSyncAnonKey", "WORKOUT_SYNC_ANON_KEY", r"sb_publishable_[A-Za-z0-9_-]+", "a publishable key (sb_publishable_…)")
    need("WorkoutSyncCaptcha", "WORKOUT_SYNC_CAPTCHA", "YES|NO", "YES or NO")
    need("WorkoutSyncGoogle", "WORKOUT_SYNC_GOOGLE", "YES|NO", "YES or NO")
    if info.get("WorkoutSyncCaptcha") != "NO":
        need("WorkoutSyncVerificationHost", "WORKOUT_SYNC_VERIFICATION_HOST", HOST, "a host name without https://")
        need("WorkoutSyncTurnstileSiteKey", "WORKOUT_SYNC_TURNSTILE_SITE_KEY", r"[A-Za-z0-9_-]{1,256}", "a site key")
    scheme = info.get("WorkoutSyncCallbackScheme")
    schemes = [name for kind in info.get("CFBundleURLTypes", []) for name in kind.get("CFBundleURLSchemes", [])]
    if not scheme or scheme not in schemes:
        found.append("WORKOUT_SYNC_CALLBACK_SCHEME is not a registered return address")
    return found


def read(path):
    with open(path, "rb") as file:
        return plistlib.load(file)


def main(arguments, environment):
    if arguments:
        found = problems(read(os.path.join(arguments[0], "Info.plist")))
        for line in found:
            print(line)
        print("This app can't sign in. " + HELP if found else "The account settings are complete.")
        return 1 if found else 0
    if environment["CONFIGURATION"] == "Debug":
        return 0
    found = problems(read(os.path.join(environment["TARGET_BUILD_DIR"], environment["INFOPLIST_PATH"])))
    device = environment["PLATFORM_NAME"] == "iphoneos"
    for line in found:
        print(f"{'error' if device else 'warning'}: Account settings: {line}.")
    if found:
        print(f"{'error' if device else 'warning'}: Nobody could sign in to this build. {HELP}")
    return 1 if found and device else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], os.environ))
