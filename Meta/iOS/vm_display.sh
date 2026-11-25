#!/bin/sh
# Point units let Tart use the main Mac display's backing scale at VM startup.
set -eu

usage() {
    cat <<'HELP'
Usage: vm_display.sh PRESET [TART_VM]
  portrait-small    768 x 1024 points
  portrait          834 x 1194 points
  portrait-large   1024 x 1366 points
  landscape        1024 x  768 points

The default VM is ladybird-monterey. Start Tart on a Retina display for HiDPI.
A running VM picks up the new configuration at its next full stop and start.
If Monterey shows tiny text, select the 2x mode inside the guest. From this
directory, run (adjust the VM name and SSH account as needed):
  ssh "admin@$(tart ip ladybird-monterey)" 'xcrun swift -' < vm_hidpi.swift
HELP
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    portrait-small) resolution=768x1024pt ;;
    portrait) resolution=834x1194pt ;;
    portrait-large) resolution=1024x1366pt ;;
    landscape) resolution=1024x768pt ;;
    *) usage >&2; exit 2 ;;
esac
if [ "$#" -gt 2 ]; then
    usage >&2
    exit 2
fi
vm=${2:-ladybird-monterey}
tart set "$vm" --display "$resolution" --no-display-refit
printf '%s will use %s at its next start.\n' "$vm" "$resolution"
