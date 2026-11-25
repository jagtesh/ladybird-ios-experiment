#!/bin/bash
# Install an already built Ladybird device bundle on a local iPad simulator.
set -euo pipefail
sim=${1:?usage: run_simulator.sh SIMULATOR_UDID [DEVICE_APP]}
repo=$(cd "$(dirname "$0")/../.." && pwd)
device_app=${2:-"$repo/Build/ios-release/bin/LadybirdBrowser.app"}
converter="$repo/Meta/iOS/convert_device_app_for_simulator.py"
fingerprint=$(python3 "$converter" --fingerprint "$device_app")
xcrun simctl bootstatus "$sim" -b
app=$(xcrun simctl get_app_container "$sim" org.ladybird.Ladybird app 2>/dev/null || true)
installed=""
if [[ -n "$app" ]]; then
    installed=$(plutil -extract LadybirdSimulatorSourceFingerprint raw "$app/Info.plist" 2>/dev/null || true)
fi
if [[ "$fingerprint" != "$installed" ]]; then
    stage=$(mktemp -d)
    trap 'rm -rf "$stage"' EXIT
    python3 "$converter" "$device_app" "$stage/LadybirdBrowser.app"
    xcrun simctl install "$sim" "$stage/LadybirdBrowser.app"
    app=$(xcrun simctl get_app_container "$sim" org.ladybird.Ladybird app)
    installed=$(plutil -extract LadybirdSimulatorSourceFingerprint raw "$app/Info.plist")
    [[ "$installed" == "$fingerprint" ]] || { echo "App changed during installation; retry after the build completes." >&2; exit 1; }
    echo "Installed simulator build $installed"
else
    echo "Reusing installed simulator build $installed"
fi
for helper in "$app"/*.app; do
    name=$(basename "$helper" .app)
    [[ -x "$helper/$name" ]] || chmod u+x "$helper/$name"
done
if [[ "${LADYBIRD_SIM_INSTALL_ONLY:-0}" != 1 ]]; then
    xcrun simctl launch --terminate-running-process "$sim" org.ladybird.Ladybird
fi
