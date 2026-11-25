#!/bin/bash
# Provision the Apple-silicon Tart guest used by test_monterey.py.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
vm=${LADYBIRD_VM_NAME:-ladybird-monterey}
xip=${1:-"$HOME/Downloads/Xcode_14.2.xip"}
if [[ "$xip" == --help || $# -gt 1 ]]; then
    echo "Usage: $0 [Xcode_14.2.xip]"
    echo "LADYBIRD_VM_NAME selects the VM. LADYBIRD_VM_PASSWORD supplies its admin password."
    [[ $# -le 1 ]] || exit 2
    exit 0
fi
[[ $(uname -sm) == 'Darwin arm64' && "$vm" =~ ^[[:alnum:]][[:alnum:]_.-]*$ ]] || { echo "Expected an Apple-silicon Mac and a valid VM name" >&2; exit 2; }
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
fetch_tart() {
    local url=$1 sha=$2 dest=$3
    mkdir -p "$dest"
    curl --fail --location --retry 2 --output "$dest/tart.tar.gz" "$url"
    (cd "$dest" && echo "$sha  tart.tar.gz" | shasum -a 256 --check && tar -xzf tart.tar.gz)
}
export PATH="$PATH:$HOME/.local/bin"
if ! command -v tart >/dev/null; then
    fetch_tart https://github.com/openai/tart/releases/download/2.42.0/tart.tar.gz \
        a95dda214b5f676298430d665a8174992e6b300dd20c653385b60481ae819ddf "$scratch/current"
    codesign --verify --strict "$scratch/current/tart.app"
    mkdir -p "$HOME/Applications" "$HOME/.local/bin"
    if [[ ! -e "$HOME/Applications/tart.app" ]]; then
        mv "$scratch/current/tart.app" "$HOME/Applications/tart.app"
    fi
    codesign --verify --strict "$HOME/Applications/tart.app"
    ln -s "$HOME/Applications/tart.app/Contents/MacOS/tart" "$HOME/.local/bin/tart"
fi
results="$here/../../Build/monterey-tests"
mkdir -p "$results"
inventory=$(tart list --source local --format json)
state=$(python3 -c 'import json,sys; print(next(("running" if x["Running"] else "stopped" for x in json.load(sys.stdin) if x["Name"]==sys.argv[1]),"missing"))' "$vm" <<< "$inventory")
created=no
if [[ "$state" == missing ]]; then
    test -f "$xip" || { echo "Download Xcode_14.2.xip from Apple Developer, then pass its path." >&2; exit 1; }
    # Budget for the legacy importer cache, cloned image, and Xcode extraction.
    # Tart's library lives under TART_HOME when the caller relocates it.
    storage=${TART_HOME:-"$HOME/.tart"}
    while [[ ! -d "$storage" ]]; do storage=$(dirname "$storage"); done
    available_kib=$(df -Pk "$storage" | awk 'END {print $4}')
    if (( available_kib < 60 * 1024 * 1024 )); then
        echo "Fresh Monterey setup needs 60 GiB free on $storage; $((available_kib / 1024 / 1024)) GiB available." >&2
        exit 1
    fi
    # This published Monterey image uses disk.v1. Current Tart runs the resulting VM.
    image=ghcr.io/cirruslabs/macos-monterey-base@sha256:77a2fbbf0e533200cb6b5585bbc0898e6f7f8aadd0e6e385fd0ea86b0bb2a9b4
    fetch_tart https://github.com/openai/tart/releases/download/2.20.0/tart-arm64.tar.gz \
        dbe288291b3f14f89fccb306c8737f71967934181f5b3d9bc77c5f0c1bf3309c "$scratch/importer"
    cached=$(tart list --source oci --quiet)
    "$scratch/importer/tart.app/Contents/MacOS/tart" clone "$image" "$vm"
    tart set "$vm" --disk-size 80
    if [[ "$cached" != *"ghcr.io/cirruslabs/macos-monterey-base"* ]]; then
        tart delete "$image"
    fi
    created=yes
fi
if [[ "$state" != running ]]; then
    nohup tart run "$vm" >"$results/$vm-boot.log" 2>&1 </dev/null &
fi
ip=$(tart ip "$vm" --wait 90)
ssh=(ssh -o ConnectTimeout=7 -o ServerAliveInterval=15 -o ServerAliveCountMax=3
     -o StrictHostKeyChecking=accept-new -o "HostKeyAlias=$vm"
     -o "UserKnownHostsFile=$results/known_hosts" -o NumberOfPasswordPrompts=1)
if [[ -n ${LADYBIRD_VM_PASSWORD:-} ]]; then
    printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$LADYBIRD_VM_PASSWORD"' > "$scratch/askpass"
    chmod 700 "$scratch/askpass"
    export SSH_ASKPASS="$scratch/askpass" SSH_ASKPASS_REQUIRE=force DISPLAY=local
    ssh+=(-o PubkeyAuthentication=no)
else
    ssh+=(-o BatchMode=yes)
fi
guest() { "${ssh[@]}" "admin@$ip" "$@"; }
if [[ "$state" != running ]]; then
    for attempt in {1..12}; do
        guest true && break
        sleep 2
    done
fi
guest 'case $(sw_vers -productVersion) in 12.*) sw_vers;; *) echo "Expected Monterey" >&2; exit 1;; esac'
if ! guest 'test -d /Applications/Xcode.app'; then
    test -f "$xip" || { echo "Missing $xip; download Xcode 14.2 from Apple Developer." >&2; exit 1; }
    # The pinned base has disk0s2 as its trailing APFS partition. Only grow this
    # known image; operators choose storage changes on existing custom guests.
    if [[ "$created" == yes ]]; then
        guest 'set -e; diskutil list disk0; printf "y\n" | sudo -n diskutil repairDisk disk0; sudo -n diskutil apfs resizeContainer disk0s2 0'
    fi
    guest 'df -h /System/Volumes/Data; test "$(df -k /System/Volumes/Data | tail -1 | awk '\''{print $4}'\'')" -gt 25165824' || { echo "Xcode extraction needs about 24 GiB free in the guest." >&2; exit 1; }
    echo "Installing Xcode from $xip"
    guest 'set -e; d=$(mktemp -d); trap '\''rm -rf "$d"'\'' EXIT; cd "$d"; cat > Xcode.xip; xip --expand Xcode.xip; test "$(defaults read "$PWD/Xcode.app/Contents/version.plist" ProductBuildVersion)" = 14C18; test ! -e /Applications/Xcode.app; mv Xcode.app /Applications/' < "$xip"
fi
guest '/bin/bash -s' < "$here/setup_monterey_guest.sh"
printf "Ready. Run Meta/iOS/test_monterey.py --vm %s from the host checkout.\n" "$vm"
