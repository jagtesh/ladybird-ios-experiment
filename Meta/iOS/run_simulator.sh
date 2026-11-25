#!/bin/bash
# Install an already built Ladybird device bundle on a local iPad simulator.
set -euo pipefail
sim=${1:?usage: run_simulator.sh SIMULATOR_UDID [DEVICE_APP]}
repo=$(cd "$(dirname "$0")/../.." && pwd)
device_app=${2:-"$repo/Build/ios-release/bin/LadybirdBrowser.app"}
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
python3 "$repo/Meta/iOS/convert_device_app_for_simulator.py" "$device_app" "$stage/LadybirdBrowser.app"
xcrun simctl bootstatus "$sim" -b
xcrun simctl install "$sim" "$stage/LadybirdBrowser.app"
app=$(xcrun simctl get_app_container "$sim" org.ladybird.Ladybird app)
for helper in "$app"/*.app; do
    name=$(basename "$helper" .app)
    chmod u+x "$helper/$name"
done
xcrun simctl launch --terminate-running-process "$sim" org.ladybird.Ladybird
