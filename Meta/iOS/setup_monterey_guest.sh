#!/bin/bash
# Executed inside the Monterey VM by setup_monterey.sh.
set -euo pipefail
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
test "$(plutil -extract ProductBuildVersion raw /Applications/Xcode.app/Contents/version.plist)" = 14C18 || {
    echo "Expected Xcode 14.2 (14C18) at /Applications/Xcode.app in the guest." >&2
    exit 1
}
if [[ $(env -u DEVELOPER_DIR xcode-select -p) != "$DEVELOPER_DIR" ]]; then
    sudo -n xcode-select --switch "$DEVELOPER_DIR"
fi
if ! xcodebuild -checkFirstLaunchStatus; then
    sudo -n xcodebuild -license accept
    sudo -n xcodebuild -runFirstLaunch
fi
xcodebuild -version
if ! arch -x86_64 /usr/bin/true 2>/dev/null; then
    sudo -n softwareupdate --install-rosetta --agree-to-license
fi
arch -x86_64 /usr/bin/true
runtime=com.apple.CoreSimulator.SimRuntime.iOS-12-4
simctl=(arch -x86_64 "$(xcrun -f simctl)")
runtime_available() {
    "${simctl[@]}" list runtimes -j | python3 -c 'import json,sys; sys.exit(not any(r["identifier"] == sys.argv[1] and r["isAvailable"] for r in json.load(sys.stdin)["runtimes"]))' "$runtime"
}
if ! runtime_available; then
    dest="/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 12.4.simruntime"
    test ! -e "$dest" || { echo "The installed runtime is unavailable; inspect xcrun simctl list runtimes." >&2; exit 1; }
    scratch=$(mktemp -d)
    cleanup() {
        if mount | grep -Fq " on $scratch/image "; then hdiutil detach "$scratch/image" || return; fi
        rm -rf "$scratch"
    }
    trap cleanup EXIT
    cd "$scratch"
    curl --fail --location --retry 2 --output runtime.dmg https://devimages-cdn.apple.com/downloads/xcode/simulators/com.apple.pkg.iPhoneSimulatorSDK12_4-12.4.1.1568665771.dmg
    mkdir image
    hdiutil attach -readonly -nobrowse -mountpoint "$scratch/image" runtime.dmg
    pkg=image/iPhoneSimulatorSDK12_4.pkg
    signature=$(LC_ALL=C pkgutil --check-signature "$pkg")
    grep -F 'Status: signed Apple Software' <<< "$signature"
    pkgutil --expand-full "$pkg" expanded
    test "$(plutil -extract CFBundleIdentifier raw expanded/Payload/Contents/Info.plist)" = "$runtime"
    sudo -n mkdir -p "$(dirname "$dest")"
    sudo -n mv expanded/Payload "$dest"
    hdiutil detach "$scratch/image"
    cd "$HOME"
    cleanup
    trap - EXIT
    runtime_available
fi
name='Ladybird iPad 12.4'
udid=$("${simctl[@]}" list devices -j | python3 -c '
import json,sys
ids=[d["udid"] for d in json.load(sys.stdin)["devices"].get(sys.argv[1],[]) if d["name"]==sys.argv[2]]
if len(ids)>1: raise SystemExit("Ambiguous simulator name: "+sys.argv[2])
print(ids[0] if ids else "")' "$runtime" "$name")
new_device=no
if [[ -z "$udid" ]]; then
    new_device=yes
    udid=$("${simctl[@]}" create "$name" com.apple.CoreSimulator.SimDeviceType.iPad-Air-2 "$runtime")
fi
"${simctl[@]}" bootstatus "$udid" -b
test "$("${simctl[@]}" getenv "$udid" SIMULATOR_RUNTIME_VERSION)" = 12.4
if [[ "$new_device" == yes ]]; then
    open -a "$DEVELOPER_DIR/Applications/Simulator.app" --args -CurrentDeviceUDID "$udid"
fi
echo "$name ($udid) booted with Xcode 14.2"
