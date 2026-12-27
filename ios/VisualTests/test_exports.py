"""Check every screenshot overlay against the current sources without Xcode or a simulator."""
from contextlib import ExitStack
from pathlib import Path
from shutil import copyfile
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import guide
import navigation
import prepare
import theme
from active_workout import active_export
from body import prepare_body
from exercise_history import prepare_history
from files_settings import prepare_files
from polish import prepare_polish
from program_edit import prepare_program
from weekly import prepare_weekly
from workout_correction import prepare_correction
from workout_home import prepare_home


class ScreenshotExports(unittest.TestCase):
    def test_account_preferences(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "ios/WorkoutGuyUITests").mkdir(parents=True)
            app = root / "ios/WorkoutGuy"
            app.mkdir()
            for name in ("WorkoutGuyApp.swift", "AccountView.swift"):
                copyfile(prepare.HERE.parent / "WorkoutGuy" / name, app / name)
            with patch.object(navigation, "export_tree", return_value=root):
                prepare_files("HEAD", preferences_only=True)
            account = (app / "AccountView.swift").read_text(encoding="utf8")
            self.assertIn('countdown(preferences).id("choices")', account)
            self.assertIn(".onScrollGeometryChange(for: CGSize.self) { $0.contentSize }", account)
            self.assertIn('reader.scrollTo("preferences", anchor: .bottom)', account)
            self.assertIn('reader.scrollTo("choices", anchor: .top)', account)
            tests = (root / "ios/WorkoutGuyUITests/FilesSettingsVisualTests.swift").read_text(encoding="utf8")
            self.assertIn('#if true\n        ["preferences"]', tests)
            self.assertIn('#if false\n            for id in ["settings.countdown", "settings.workoutView"]', tests)

    def test_current_sources(self):
        # Use the working tree so an edit that breaks an older overlay is
        # caught before the commit. Only the disposable copy is patched.
        overlays = (
            prepare.prepare, navigation.prepare_navigation, guide.prepare_guide,
            prepare_weekly, prepare_body, prepare_home, active_export, prepare_program,
            prepare_history, prepare_correction, prepare_files, theme.prepare_theme,
            prepare_polish,
        )
        for overlay in overlays:
            with self.subTest(overlay=overlay.__name__), TemporaryDirectory() as tmp, ExitStack() as stack:
                root = Path(tmp)
                source = prepare.HERE.parent
                (root / "ios/WorkoutGuyUITests").mkdir(parents=True)
                for folder in ("WorkoutGuy", "WorkoutKit/Sources/WorkoutStore"):
                    dest = root / "ios" / folder
                    dest.mkdir(parents=True)
                    for file in (source / folder).glob("*.swift"):
                        copyfile(file, dest / file.name)
                for module in (prepare, navigation, guide, theme):
                    stack.enter_context(patch.object(module, "export_tree", return_value=root))
                self.assertEqual(overlay("HEAD"), root)
                tests = root / "ios/WorkoutGuyUITests"
                self.assertTrue(any(tests.glob("*VisualTests.swift")))
                if (tests / "ControlsFixture.swift").exists():
                    # Older baselines don't provide the fixture's XCUIElement extension.
                    sources = [p.read_text(encoding="utf8") for p in tests.glob("*.swift")]
                    self.assertEqual(sum(s.count("func settlesOnScreen(") for s in sources), 1)
                if overlay in (prepare_body, prepare_weekly):
                    history = (root / "ios/WorkoutGuy/HistoryView.swift").read_text(encoding="utf8")
                    self.assertIn('reader.scrollTo("body.notice", anchor: .center)', history)
                    if overlay == prepare_weekly:
                        start = history.index("ProgressOverview(history: history)")
                        end = history.index("BodyMeasurementsView {", start)
                        self.assertIn('reader.scrollTo("weekly.map"', history[start:end])


if __name__ == "__main__":
    unittest.main()
