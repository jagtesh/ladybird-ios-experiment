#!/bin/sh
# Entry point for iPad build and deployment workflows.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
case "${1:-}" in
    simulator)
        shift
        "$here/setup_monterey.sh" "${LADYBIRD_XCODE_XIP:-$HOME/Downloads/Xcode_14.2.xip}"
        exec "$here/test_monterey.py" --vm "${LADYBIRD_VM_NAME:-ladybird-monterey}" "$@"
        ;;
    device)
        shift
        exec python3 "$here/package_sideload.py" --install "$@"
        ;;
    jailbreak-deb)
        shift
        exec "$here/deploy_ipad.py" "$@"
        ;;
    *)
        echo "Usage: $0 simulator [--udid SIMULATOR_UDID] [--app SIMULATOR_APP]" >&2
        echo "       $0 device --app DEVICE_APP --profile MOBILEPROVISION --udid DEVICE_UDID --identity CERTIFICATE_SHA1 --output IPA [--release NUMBER]" >&2
        echo "       $0 jailbreak-deb --udid DEVICE_UDID --identity SSH_KEY --release NUMBER" >&2
        test "${1:-}" = --help && exit 0
        exit 2
        ;;
esac
