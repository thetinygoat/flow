#!/bin/sh
# Everything that must pass before work is called done.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
LOG="$(mktemp -t flow-check)"

step() {
    name="$1"
    shift
    if "$@" >"$LOG" 2>&1; then
        echo "ok    $name"
    else
        echo "FAIL  $name"
        tail -40 "$LOG"
        echo "full output: $LOG"
        exit 1
    fi
}

step "generate project" xcodegen generate
step "format" xcrun swift-format lint --strict -r Sources Tests Tools
step "tests" xcodebuild test -project flow.xcodeproj -scheme flow -destination 'platform=macOS'
step "release script tests" uv run --with pytest pytest scripts/release_test.py
rm -f "$LOG"
