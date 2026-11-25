#!/bin/sh
# Native touch regression on an already configured Ladybird device build.
set -eu
exec python3 "$(dirname "$0")/test_interaction.py" "$@"
