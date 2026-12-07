#!/bin/bash
# Runs the tests. Without Xcode installed (Command Line Tools only), the Swift Testing
# macro plugin is not on the default search path, so we pass the path by hand.
set -euo pipefail

cd "$(dirname "$0")/.."
DEV_DIR="$(xcode-select -p)"
PLUGIN_DIR="$DEV_DIR/usr/lib/swift/host/plugins/testing"

if [[ "$DEV_DIR" == */CommandLineTools && -d "$PLUGIN_DIR" ]]; then
    exec swift test -Xswiftc -plugin-path -Xswiftc "$PLUGIN_DIR" "$@"
else
    exec swift test "$@"
fi
