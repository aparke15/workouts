"""Install the dedicated SwiftUI test host in a disposable git export only."""
from pathlib import Path
import shutil
import sys

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here.parent / "VisualTests"))
from prepare import export_tree

dest = export_tree("HEAD", "demo")
shutil.copyfile(dest / "ios/DemoTests/DemoHost.swift", dest / "ios/WorkoutGuy/WorkoutGuyApp.swift")
shutil.copyfile(dest / "ios/DemoTests/DemoTests.swift", dest / "ios/WorkoutGuyUITests/DemoTests.swift")
print(dest)
