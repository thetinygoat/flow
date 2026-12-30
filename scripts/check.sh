#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
uv run --no-project scripts/ghostty.py
xcodegen generate
xcodebuild -quiet -project flow.xcodeproj -scheme flow -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath .build/Xcode build test
