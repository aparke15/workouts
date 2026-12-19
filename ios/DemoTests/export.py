"""Install the dedicated SwiftUI test host in a disposable git export only."""
from pathlib import Path
import json
import shutil
import sys

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here.parent / "VisualTests"))
from prepare import export_tree

dest = export_tree("HEAD", "demo")
shutil.copyfile(dest / "ios/DemoTests/DemoHost.swift", dest / "ios/WorkoutGuy/WorkoutGuyApp.swift")
shutil.copyfile(dest / "ios/DemoTests/DemoTests.swift", dest / "ios/WorkoutGuyUITests/DemoTests.swift")
# Exercise the actual integrity failure and retry path with a synthetic
# descriptor in the disposable copy. No real catalog entry changes.
index = dest / "ios/WorkoutGuy/ExerciseDemo/demo-index.json"
manifest = json.loads(index.read_text())
item = manifest["demos"]["bench press"]
manifest["demos"]["broken test fixture"] = {**item, "track": {**item["track"], "digest": "invalid"}}
index.write_text(json.dumps(manifest))
print(dest)
