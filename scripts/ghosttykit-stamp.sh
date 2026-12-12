#!/bin/sh
# Prints what GhosttyKit is built from: the ghostty commit checked out in
# Vendor/ghostty, marked dirty when that tree has local changes.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/Vendor/ghostty"
commit="$(git rev-parse HEAD)"
if [ -n "$(git status --porcelain)" ]; then
  echo "ghostty $commit dirty"
else
  echo "ghostty $commit"
fi
