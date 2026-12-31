# Runs beside the tests: streams the log, keeps the app's binaries and names the stacks while the simulator is up.
cd "$(dirname "$0")"; mkdir -p out
(while true; do
  xcrun simctl spawn booted log stream --style ndjson --predicate 'eventMessage CONTAINS "nvalid frame" OR eventMessage CONTAINS "PROBESTEP"' >> out/log.json 2>> out/stream.err
  sleep 1
done) &
while true; do
  sleep 15
  app=$(xcrun simctl get_app_container booted "$1" app 2>/dev/null) && mkdir -p out/app && cp "$app"/WorkoutGuy "$app"/*.dylib out/app/ 2>/dev/null
  [ -s out/log.json ] && python3 report.py out/log.json "xcrun simctl spawn booted $PWD/sym" out/app/* > out/new.txt 2> out/report.err && mv out/new.txt out/report.txt
done
